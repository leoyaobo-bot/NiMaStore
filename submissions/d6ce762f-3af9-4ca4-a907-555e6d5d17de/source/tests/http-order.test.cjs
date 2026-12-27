const {test} = require('node:test');
const assert = require('node:assert/strict');
const {readFileSync} = require('node:fs');
const vm = require('node:vm');
const source = readFileSync(require.resolve('../ui/rail-http-order.js'), 'utf8');
const origin = 'https://kyfw.12306.cn';

function session(seat, code, names, {override={},retryHeader,train='G547',layout="",mayPrepare,missing, family=false,noChildSeat=false,challenge=false, redirect=false, wrongDate=false, berths, canChooseBeds='N', isCanChooseMid='N', unpaidAt, limitAt}={}) {
  const requests = [];
  const trip = {station_train_code:train, from_station_telecode:'VNP', to_station_telecode:'AOH',
    start_time:{hours:6,minutes:18}, train_date:{year:126,month:11,date:wrongDate?14:13},
    isShowPassCode:null, train_no:'TRAIN'};
  const info = {limitBuySeatTicketDTO:{ticket_seat_codeMap:{1:[{id:code,value:seat}]}},
    purpose_codes:'00', train_location:'AB', leftTicketStr:'LEFT', key_check_isChange:'CHECK', displayHint:'SPACE'};
  if(family&&!noChildSeat) info.limitBuySeatTicketDTO.ticket_seat_codeMap[2]=[{id:code,value:seat}];
  const html = [layout,
    "var globalRepeatSubmitToken='TOKEN';",
    "var if_check_slide_passcode='0';",
    'var ticketInfoForPassengerForm=' + JSON.stringify(info).replace(/"/g, "'").replace("SPACE", "\\xA0") + ';',
    'var orderRequestDTO=' + JSON.stringify(trip).replace(/"/g, "'") + ';'
  ].join('\n') + '\n';
  const people = names.map((passenger_name,i) => ({passenger_name,passenger_type:family&&i?'2':'1',passenger_id_type_code:'1',
    passenger_id_no:'EXAMPLE'+i,allEncStr:'EXAMPLE'}));
  if (family) people.forEach(p=>p.is_buy_ticket='N');
  if (missing) delete people[1][missing];
  const replies = {
    getPassengerDTOs:{data:{normal_passengers:people}},
    checkOrderInfo:{status:true,data:{submitStatus:true,ifShowPassCode:challenge?'Y':'N',canChooseBeds,isCanChooseMid}},
    getQueueCount:{status:true,data:{op_2:'false'}},
    confirmSingleForQueue:{status:true,data:{submitStatus:true}},
    queryOrderWaitTime:{status:true,data:{queryOrderWaitTimeStatus:true,orderId:'EXAMPLE'}},
    resultOrderForDcQueue:{status:true,data:{submitStatus:true}}
  };
  const context = vm.createContext({
    location:{origin}, URLSearchParams, AbortSignal, mayPrepare,
    plan:{date:'2026-12-13',train,fromCode:'VNP',toCode:'AOH',departure:'06:18',seat,names,ticketTypes:family?['1','2']:undefined,rosterTypes:family?['1','2']:undefined,berths:berths&&JSON.stringify(berths)},
    async fetch(url,{body,redirect:follow}) {
      const method = new URL(url,origin).pathname.split('/').pop();
      requests.push({method,body});
      assert.equal(follow,'error');
      if (method === 'queryOrderWaitTime' && redirect) throw new TypeError('redirect');
      return {ok:true,status:200,headers:{get:k=>k==="Retry-After"?retryHeader:null},text:async()=>html,json:async()=>override[method] ?? (method===unpaidAt ?
        {status:false,messages:['您有一笔未完成的订单']} : method===limitAt ?
        {status:method==='queryOrderWaitTime',data:{queryOrderWaitTimeStatus:false,submitStatus:false,
          msg:'对不起，由于您取消次数过多，今日将不能继续受理您的订票请求'}} : replies[method])};
    }
  });
  return {requests,step:phase=>{
    context.phase=phase;
    return vm.runInContext('(async()=>{' + source + '})()',context);
  }};
}

test('普通席位和默认分铺分别使用当前预订返回的售票席别，并关联最终订单号', async () => {
  for (const [seat,code,names] of [['商务座','9',['示例一']],['二等座','O',['示例一']],['一等座','M',['示例一','示例二']],
    ['软卧','4',['示例一','示例二']],['硬卧','3',['示例一','示例二']],
    ['一等卧','I',['示例一','示例二']],['二等卧','J',['示例一','示例二']],
    ['高级软卧','6',['示例一']],['动卧','F',['示例一']],['硬座','1',['示例一']],['软座','2',['示例一']]]) {
    const mock=session(seat,code,names);
    assert.equal((await mock.step('prepare')).status,'ready');
    assert.equal((await mock.step('confirm')).status,'queued');
    assert.equal((await mock.step('confirm')).status,'unknown');
    assert.equal((await mock.step('poll')).orderID,'EXAMPLE');
    const confirmations=mock.requests.filter(r=>r.method==='confirmSingleForQueue');
    assert.equal(confirmations.length,1);
    const fields=confirmations[0].body;
    assert.deepEqual(fields.get('passengerTicketStr').split('_').map(row=>row.split(',')[0]),names.map(()=>code));
    assert.equal(fields.get('seatDetailType'),'000');
    assert.equal(mock.requests.at(-1).body.get('orderSequence_no'),'EXAMPLE');
  }
});

test('铁路要求验证或填写页行程不符时回到官方流程，排队跳转时保留待核实', async () => {
  for (const options of [{challenge:true},{wrongDate:true}]) {
    const mock=session('二等座','O',['示例一'],options);
    assert.equal((await mock.step('prepare')).status,'unverified');
    assert.equal((await mock.step('confirm')).status,'unknown');
    assert.ok(!mock.requests.some(r=>r.method==='confirmSingleForQueue'));
  }
  const mock=session('二等座','O',['示例一'],{redirect:true});
  assert.equal((await mock.step('prepare')).status,'ready');
  assert.equal((await mock.step('confirm')).status,'queued');
  assert.equal((await mock.step('poll')).status,'unknown');
  assert.equal(mock.requests.filter(r=>r.method==='confirmSingleForQueue').length,1);
});

test('指定铺位按下中上的顺序提交，软卧没有中铺时走官网确认', async () => {
  const names=['示例一','示例二'];
  const preferred=session('硬卧','3',names,{berths:{'上铺':1,'下铺':1},canChooseBeds:'Y',isCanChooseMid:'Y'});
  assert.equal((await preferred.step('prepare')).status,'ready');
  assert.equal((await preferred.step('confirm')).status,'queued');
  assert.equal(preferred.requests.at(-1).body.get('seatDetailType'),'101');
  for(const options of [
    {berths:{'中铺':1},canChooseBeds:'Y'},
    {berths:{'下铺':3},canChooseBeds:'Y'},
    {berths:{'下铺':1},canChooseBeds:'N'}
  ]){
    const unsupported=session('软卧','4',names,options);
    assert.equal((await unsupported.step('prepare')).status,'unverified');
    assert.equal((await unsupported.step('confirm')).status,'unknown');
    assert.ok(!unsupported.requests.some(r=>r.method==='confirmSingleForQueue'));
  }
});

test('铁路提示有旧待支付单时，不开始轮询，也不把旧单当成新单',async()=>{
  for(const unpaidAt of ['checkOrderInfo','confirmSingleForQueue']){
    const blocked=session('二等座','O',['示例一'],{unpaidAt});
    assert.equal((await blocked.step('prepare')).status,unpaidAt==='checkOrderInfo'?'blocked':'ready');
    assert.equal((await blocked.step('confirm')).status,unpaidAt==='confirmSingleForQueue'?'blocked':'unknown');
    assert.equal((await blocked.step('poll')).status,'unknown');
    assert.ok(!blocked.requests.some(r=>r.method==='queryOrderWaitTime'));
  }
});

test('取消次数限制在预检、提交、排队或结果确认均作为明确拒单处理',async()=>{
  for(const limitAt of ['checkOrderInfo','getQueueCount','confirmSingleForQueue','queryOrderWaitTime','resultOrderForDcQueue']){
    const trial=session('二等座','O',['示例一'],{limitAt});
    const prepared=(await trial.step('prepare')).status;
    if(['checkOrderInfo','getQueueCount'].includes(limitAt)){
      assert.equal(prepared,'accountBlocked');
      assert.ok(!trial.requests.some(r=>r.method==='confirmSingleForQueue'));
      continue;
    }
    assert.equal(prepared,'ready');
    const confirmed=(await trial.step('confirm')).status;
    assert.equal(confirmed,limitAt==='confirmSingleForQueue'?'accountBlocked':'queued');
    if(confirmed==='queued')assert.equal((await trial.step('poll')).status,'accountBlocked');
    assert.equal(trial.requests.filter(r=>r.method==='confirmSingleForQueue').length,1);
  }
});

test('未提交时区分行程、乘车人核验、身份核验和账户限制',async()=>{
  for(const [opts,pattern] of [[{wrongDate:true},/日期/],[{challenge:true},/身份核验/]]){
    const r=await session('二等座','O',['甲','乙'],opts).step('prepare');
    assert.equal(r.status,'unverified');
    assert.match(r.reason,pattern);
  }
  const duplicate=await session('二等座','O',['甲','甲']).step('prepare');
  assert.match(duplicate.reason,/乘车人/);
  const limited=await session('二等座','O',['甲'],{limitAt:'getPassengerDTOs'}).step('prepare');
  assert.equal(limited.status,'accountBlocked');
});

test('同行成人儿童分开出票，卧铺保持同席别，儿童席别缺失时不提交',async()=>{
  for (const [seat,code] of [['软卧','4'],['硬卧','3'],['二等座','O']]) {
    const s=session(seat,code,['甲','乙'],{family:true});
    assert.equal((await s.step('prepare')).status,'ready');
    assert.equal((await s.step('confirm')).status,'queued');
    for(const r of s.requests.filter(x=>['checkOrderInfo','confirmSingleForQueue'].includes(x.method))){
      assert.deepEqual(r.body.get('passengerTicketStr').split('_').map(x=>x.split(',')[2]),['1','2']);
      assert.match(r.body.get('oldPassengerStr'),/,2_$/);
    }
    const missing=session(seat,code,['甲','乙'],{family:true,noChildSeat:true});
    assert.match((await missing.step('prepare')).reason,/儿童/);
  }
});

test('名单标记 N 不代替铁路核验，缺字段时区分儿童证件和加密信息',async()=>{
  for(const [missing,match] of [['passenger_id_type_code',/证件类型/],['passenger_id_no',/证件号码/],['allEncStr',/加密信息/]]){
    const s=session('一等座','M',['甲','乙'],{family:true,missing});
    const r=await s.step('prepare');
    assert.match(r.reason,/第2位.*儿童/);
    assert.match(r.reason,match);
    assert.ok(!s.requests.some(x=>x.method==='checkOrderInfo'));
  }
  const limited=session('一等座','M',['甲','乙'],{family:true,limitAt:'checkOrderInfo'});
  assert.equal((await limited.step('prepare')).status,'accountBlocked');
});

test('按阶段展示铁路原因，诊断仅保留状态，不包含表单和原文',async()=>{
  for(const [method,stage,reply,expected] of [
    ['checkOrderInfo','订单预检',{status:true,data:{submitStatus:false,errMsg:'示例乙的票种不符，证件号123456789012345678'}},'票种不符'],
    ['checkOrderInfo','订单预检',{status:false,messages:['请检查<a href="/order">未完成订单</a>']},'未完成订单'],
    ['getQueueCount','排队资格',{status:false,messages:['该席别余票不足']},'余票不足'],
    ['confirmSingleForQueue','提交订单',{status:true,data:{submitStatus:false,msg:'乘车日期冲突'}},'乘车日期冲突'],
    ['queryOrderWaitTime','排队回执',{status:false,message:'系统繁忙'},'系统繁忙']
  ]){
    const s=session('一等座','M',['示例甲','示例乙'],{family:true,override:{[method]:reply}});
    let r=await s.step('prepare');
    if(r.status==='ready') r=await s.step('confirm');
    if(r.status==='queued') r=await s.step('poll');
    assert.equal(r.status,expected==='未完成订单'?'blocked':method==='confirmSingleForQueue'?'rejected':method==='queryOrderWaitTime'?'unknown':'unverified');
    assert.ok((r.reason||r.detail).includes(stage) && (r.reason||r.detail).includes(expected));
    assert.doesNotMatch(JSON.stringify(r),/示例乙|123456789012345678|EXAMPLE|TOKEN/);
    assert.match(r.trace.at(-1),new RegExp(method+' HTTP 200'));
    assert.ok(!JSON.stringify(r.trace).includes(expected));
  }
});

test('频繁提示必须有明确拒绝且允许稍后重试，未确认或已受理不能再发', async()=>{
  const msg='您的请求过于频繁，请稍后重试！';
  for (const [data,status] of [
    [{submitStatus:false,msg},'rateLimited'],
    [{submitStatus:false,errMsg:msg,retryable:false},'rejected'],
    [{submitStatus:false,msg,retryAfter:60},'rateLimited'],
    [{submitStatus:false,msg,retryAfter:'bad'},'rejected'],
    [{submitStatus:false,msg:'请求频繁'},'rejected'],
    [{submitStatus:false,msg:'系统繁忙，请稍后重试！'},'rejected'],
    [{msg},'unknown'],[{submitStatus:true,msg},'queued']
  ]) {
    const s=session('二等座','O',['甲','乙'],{override:{confirmSingleForQueue:{status:true,data}}});
    await s.step('prepare');
    const result=await s.step('confirm');
    assert.equal(result.status,status);
    if(status==='rateLimited') assert.match(result.detail,/请求过于频繁/);
  }
});

test('停发信号阻止下一步预检，已提交的仍接收排队回执',async()=>{
  let allowed=true;
  const s=session('二等座','O',['甲'],{mayPrepare:()=>allowed});
  assert.equal((await s.step('prepare')).status,'ready');
  assert.equal((await s.step('confirm')).status,'queued');
  allowed=false;
  assert.equal((await s.step('poll')).status,'confirmed');
  const t=session('二等座','O',['甲'],{mayPrepare:()=>t.requests.length<2});
  assert.equal((await t.step('prepare')).status,'unverified');
  assert.deepEqual(t.requests.map(r=>r.method),['initDc','getPassengerDTOs']);
});

test('铁路允许选座时单人按 D、C、F、A，二等座双人同排 D、F', async () => {
  for (const [seat,code,count,enabled,allowed,expected] of [
    ['二等座','O',1,'Y','MO','1D'], ['一等座','M',1,'Y','MO','1D'],
    ['优选一等座','D',1,'Y','MOP9QD','1D'], ['特等座','P',1,'Y','P','1C'],
    ['二等座','O',2,'Y','MO','1D1F'], ['一等座','M',2,'Y','MO',''],
    ['二等座','O',2,'N','MO',''], ['二等座','O',2,'Y','M',''],
    ['无座','O',2,'Y','MO',''], ['二等座','O',3,'Y','MO',''], ['一等座','M',3,'Y','MO',''],
    ['二等座','O',1,'N','MO',''], ['二等座','O',1,'Y','M',''],
    ['二等座','O',1,'Y',undefined,''], ['商务座','9',1,'Y','MOP9QD','1C'],
    ['无座','O',1,'Y','MO',''], ['软卧','4',1,'Y','4','']
  ]) {
    const mock=session(seat,code,['甲','乙','丙'].slice(0,count),{override:{
      checkOrderInfo:{status:true,data:{submitStatus:true,canChooseSeats:enabled,choose_Seats:allowed}}
    }});
    assert.equal((await mock.step('prepare')).status,'ready');
    assert.equal((await mock.step('confirm')).status,'queued');
    assert.equal(mock.requests.at(-1).body.get('choose_seats'),expected,seat+count);
  }
});

test('单人只提交布局内优先级最高的一个位置，无匹配时系统分配',async()=>{
  for(const [positions,expected] of [['ABCDF','1D'],['ACF','1C'],['AF','1F'],['A','1A'],['B','']]) {
    const layout='<div class="sel-item" id="erdeng1">'+Array.from(positions,x=>'<a id="1'+x+'"></a>').join('')+
      '</div><div class="sel-item" id="tedeng1"><a id="1D"></a></div>';
    const s=session('二等座','O',['甲'],{layout,override:{
      checkOrderInfo:{status:true,data:{submitStatus:true,canChooseSeats:'Y',choose_Seats:'MO'}}
    }});
    assert.equal((await s.step('prepare')).status,'ready');
    assert.equal((await s.step('confirm')).status,'queued');
    assert.equal(s.requests.at(-1).body.get('choose_seats'),expected);
  }
});

test('商务座双座布局优先 F，特等座四座布局优先 D',async()=>{
  for (const [seat,code,train,expected] of [['商务座','9','G547','1F'],['特等座','P','G895','1D']]) {
    const s=session(seat,code,['甲'],{train,layout:"var dw_flag = '0,0,0,S,0';",override:{
      checkOrderInfo:{status:true,data:{submitStatus:true,canChooseSeats:'Y',choose_Seats:'MOP9'}}
    }});
    assert.equal((await s.step('prepare')).status,'ready');
    assert.equal((await s.step('confirm')).status,'queued');
    assert.equal(s.requests.at(-1).body.get('choose_seats'),expected);
  }
});

test('双人二等座只选同排 D 和 F，缺一时交由铁路分配', async () => {
  for (const [ids,expected] of [['1A 1B 1C 1D 1F','1D1F'],['1D 2F',''],['1A 1C 1F','']]) {
    const layout='<div class="sel-item" id="erdeng1">'+ids.split(' ').map(id=>'<a id="'+id+'"></a>').join('')+'</div>';
    const s=session('二等座','O',['甲','乙'],{layout,override:{
      checkOrderInfo:{status:true,data:{submitStatus:true,canChooseSeats:'Y',choose_Seats:'MO'}}
    }});
    assert.equal((await s.step('prepare')).status,'ready');
    assert.equal((await s.step('confirm')).status,'queued');
    assert.equal(s.requests.at(-1).body.get('choose_seats'),expected);
  }
});

test('明确限频采用服务端较长等待时间',async()=>{
  const data={submitStatus:false,msg:'您的请求过于频繁，请稍后重试！',retryAfter:3};
  const s=session('二等座','O',['甲','乙'],{retryHeader:'8',override:{confirmSingleForQueue:{status:true,data}}});
  await s.step('prepare');
  const result=await s.step('confirm');
  assert.equal(result.status,'rateLimited');
  assert.equal(result.retrySeconds,8);
});

test('预检繁忙携带等待提示，身份核验、禁止重试和已发请求不进入预检重试',async()=>{
  const busy={submitStatus:false,errMsg:'系统忙，请稍后重试',retryAfter:3};
  for(const data of [busy,{...busy,retryable:false},{...busy,ifShowPassCode:'Y'}]){
    const s=session('二等座','O',['甲'],{retryHeader:'2',override:{checkOrderInfo:{status:true,data}}});
    const result=await s.step('prepare');
    if(data===busy) assert.equal(result.transient.waits.join(','),'2,3');
    else assert.equal(result.transient,undefined);
    assert.ok(!s.requests.some(x=>x.method==='confirmSingleForQueue'));
  }
  const s=session('二等座','O',['甲'],{override:{confirmSingleForQueue:{status:true,data:busy}}});
  await s.step('prepare');
  const result=await s.step('confirm');
  assert.equal(result.status,'rejected');
  assert.equal(result.transient,undefined);
});

// Runs in the isolated world of the signed-in railway session.
if (location.origin !== 'https://kyfw.12306.cn') return {status:'unverified'};
const trace=[];
let lastResponse;
const stages={getPassengerDTOs:'读取乘车人',checkOrderInfo:'订单预检',getQueueCount:'排队资格检查',
  confirmSingleForQueue:'提交订单',queryOrderWaitTime:'排队回执',resultOrderForDcQueue:'出票回执'};
const notice = reply => {
  const fields=x=>[x?.errMsg,x?.errorMsg,x?.message,x?.msg,x?.messages];
  const values=[...fields(reply?.data),...fields(reply),reply?.data].flat();
  for (const value of values) {
    const raw=typeof value==='string' ? value.replace(/<a\s+href=["'][^"'<>]*["']\s*>([^<>]*)<\/a>/gi,'$1') : value;
    if(typeof raw!=='string' || raw.length>512 || /<|>|https?:|cookie|token|allEncStr|passengerTicketStr|sessionId|[{}]/i.test(raw)) continue;
    let text=raw.replace(/\s+/g,' ').trim();
    if(!text || /^(成功|操作成功|请求成功|ok|true|false|success)[。!！]?$/i.test(text)) continue;
    for(const name of plan.names) if(name) text=text.split(name).join('乘车人');
    text=text.replace(/[A-Za-z0-9_-]{7,}/g,'***');
    if(text && text!=='***') return text.slice(0,160);
  }
  return '';
};
const send = async (path, fields, html = false) => {
  if (phase==='prepare' && typeof mayPrepare==='function' && !mayPrepare()) throw Error('stopped');
  lastResponse = undefined;
  const endpoint=path.split('?')[0].split('/').pop();
  const i=trace.push(endpoint+' noResponse')-1;
  const response = await fetch('/otn/' + path, {
    method: fields ? 'POST' : 'GET',
    body: fields ? new URLSearchParams(fields) : undefined,
    headers: {'X-Requested-With':'XMLHttpRequest'},
    redirect: 'error', cache: 'no-store', signal: AbortSignal.timeout(5000)
  });
  lastResponse = {stage:stages[endpoint],httpStatus:response.status,redirectHost:response.redirectHost,
    retryAfter:response.headers?.get('Retry-After')};
  trace[i]=endpoint+' HTTP '+(Number.isInteger(response.status)?response.status:0);
  if (!response.ok) throw Error('Railway HTTP error');
  if(html) return response.text();
  const reply=await response.json();
  const flags={status:reply?.status,submitStatus:reply?.data?.submitStatus,
    op_2:reply?.data?.op_2,waitStatus:reply?.data?.queryOrderWaitTimeStatus};
  for(const [key,value] of Object.entries(flags)) {
    if([true,false,'true','false'].includes(value)) trace[i]+=' '+key+'='+JSON.stringify(value);
  }
  lastResponse.reply=reply;
  return reply;
};
const store = typeof scope === "undefined" ? globalThis : scope;
const state = store.railHTTPOrder;
const hasUnpaidNotice = reply => {
  const messages = Array.isArray(reply?.messages) ? reply.messages.join(' ') : reply?.messages || '';
  const detail = reply?.data?.errMsg || reply?.data?.message || '';
  return /未(?:完成|处理|支付)的?(?:车票)?订单|待支付订单|未付款订单/.test(messages + ' ' + detail);
};
const cancellationLimit = reply => [reply?.msg,reply?.message,reply?.messages,reply?.data,reply?.data?.msg,
  reply?.data?.message,reply?.data?.errMsg,reply?.data?.messages].flat().some(message =>
    typeof message === 'string' && /取消次数过多.{0,12}(?:今日|当天).{0,14}不能继续受理/.test(message));
const berthLevels = ['下铺','中铺','上铺'];
const run=async()=>{
if (phase === 'clear') {
  delete store.railHTTPOrder;
  return {status:'cleared'};
}
if (phase === 'prepare') {
  let stage='读取行程';
  const invalid=reason=>({status:'unverified',reason});
  delete store.railHTTPOrder;
  try {
    const html = typeof draftHTML === 'string' ? draftHTML : await send('confirmPassenger/initDc', {_json_att:''}, true);
    const read = key => html.match(new RegExp('var\\s+' + key + '\\s*=\\s*(.*?);\\s*\\n'))?.[1];
    const parse = key => JSON.parse(read(key).replace(/'([^'\\]*(?:\\.[^'\\]*)*)'/g, (_, value) =>
      '"' + value.replace(/(?<!\\)\\x([0-9a-f]{2})/gi, "\\u00$1").replace(/\\'/g, "'").replace(/(?<!\\)"/g, '\\"') + '"'));
    const token = read('globalRepeatSubmitToken')?.match(/^['"]([A-Za-z0-9]+)['"]$/)?.[1];
    const trip = parse('orderRequestDTO');
    const info = parse('ticketInfoForPassengerForm');
    const d = trip.train_date;
    const date = new Date(Date.UTC(1900 + d.year, d.month, d.date)).toISOString().slice(0, 10);
    if (!token) return invalid('未能读取提交凭据');
    if (date !== plan.date) return invalid('乘车日期不一致');
    if (trip.station_train_code !== plan.train) return invalid('铁路返回的车次与所选车次不一致');
    if (trip.from_station_telecode !== plan.fromCode || trip.to_station_telecode !== plan.toCode)
      return invalid('出发站或到达站不一致');
    if ([trip.start_time?.hours,trip.start_time?.minutes].map(n => String(n).padStart(2,'0')).join(':') !== plan.departure)
      return invalid('发车时间不一致');
    if (![null,0,'0','N'].includes(trip.isShowPassCode) ||
        !/^['"]0['"]$/.test(read('if_check_slide_passcode') || '')) return invalid('请在铁路 12306 完成身份核验');
    const base = {_json_att:'', REPEAT_SUBMIT_TOKEN:token};
    stage='读取乘车人';
    const roster=await send('confirmPassenger/getPassengerDTOs', base);
    if (cancellationLimit(roster)) return {status:'accountBlocked'};
    if (hasUnpaidNotice(roster)) return {status:'blocked'};
    const passengers=roster.data?.normal_passengers;
    const options = info.limitBuySeatTicketDTO?.ticket_seat_codeMap?.['1'];
    const seat = options?.find(option => option.value === plan.seat)?.id;
    if (!Array.isArray(passengers)) return invalid('未能读取乘车人名单');
    if (!seat) return invalid('未能在订单确认资料中匹配所选席别');
    if (!plan.names.length || new Set(plan.names).size!==plan.names.length) return invalid('乘车人为空或重复');
    const people = plan.names.map(name => passengers.filter(person => person.passenger_name === name));
    if (people.some(matches => matches.length !== 1)) return invalid('未找到乘车人或存在同名乘车人');
    const types=plan.ticketTypes ?? plan.names.map(()=>'1');
    for (const [i,[p]] of people.entries()) {
      if (!['1','2'].includes(types[i]) || p.passenger_type !== (plan.rosterTypes?.[i] ?? '1'))
        return invalid('乘车人票种已变化，请刷新名单');
      // Successful railway prechecks also return is_buy_ticket=N on the roster.
      const who='第'+(i+1)+'位乘车人（'+(types[i]==='2'?'儿童票':'全价票')+'）';
      if (!p.passenger_id_type_code) return invalid(who+'缺少证件类型');
      if (!p.passenger_id_no) return invalid(who+'缺少证件号码');
      if (!p.allEncStr) return invalid(who+'缺少铁路加密信息，请刷新名单');
      if (types[i]==='2' && !info.limitBuySeatTicketDTO.ticket_seat_codeMap['2']?.some(x=>x.value===plan.seat && x.id===seat))
        return invalid('未能匹配该席别的儿童票');
    }
    const rows = people.map(([p]) => p);
    const person = {
      passengerTicketStr: rows.map((p,i) => [seat,'0',types[i],p.passenger_name,p.passenger_id_type_code,
        p.passenger_id_no,p.mobile_no || '','N',p.allEncStr].join(',')).join('_'),
      oldPassengerStr: rows.map(p => [p.passenger_name,p.passenger_id_type_code,p.passenger_id_no,p.passenger_type].join(',') + '_').join('')
    };
    stage="核验订单";
    const check = await send('confirmPassenger/checkOrderInfo', {...base,...person,cancel_flag:'2',
      bed_level_order_num:'0'.repeat(30),tour_flag:'dc',whatsSelect:'1',scene:'nc_login'});
    if (cancellationLimit(check)) return {status:'accountBlocked'};
    if (hasUnpaidNotice(check)) return {status:'blocked'};
    if (![undefined,null,0,'0','N'].includes(check.data?.ifShowPassCode)) return invalid('请在铁路 12306 完成身份核验');
    if (!check.status || check.data?.submitStatus !== true) return invalid('未能确认预检通过');
    let seatDetailType = '000';
    if (plan.berths) {
      stage='核验铺位';
      const requested = JSON.parse(plan.berths);
      if (!requested || Array.isArray(requested) || typeof requested !== 'object' ||
          Object.keys(requested).length === 0 ||
          Object.entries(requested).some(([level,count]) => !berthLevels.includes(level) ||
            !Number.isSafeInteger(count) || count < 1 || count > 9) ||
          Object.values(requested).reduce((total,count) => total + count, 0) > rows.length ||
          check.data.canChooseBeds !== 'Y' ||
          (requested['中铺'] && check.data.isCanChooseMid !== 'Y')) return invalid('未能核对所选铺位和数量');
      seatDetailType = berthLevels.map(level => requested[level] || 0).join('');
    }
    const purpose_codes = info.purpose_codes;
    const train_location = info.train_location || trip.train_location;
    if (!purpose_codes || !train_location || !info.leftTicketStr || !info.key_check_isChange || !trip.train_no)
      return invalid('铁路返回的排队凭据不完整');
    stage='核验排队资格';
    const weekday = new Date(plan.date + 'T00:00:00Z').toUTCString().split(' ');
    const train_date = [weekday[0].slice(0,-1),weekday[2],weekday[1],weekday[3]].join(' ') +
      ' 00:00:00 GMT+0800 (中国标准时间)';
    const queue = await send('confirmPassenger/getQueueCount', {...base,train_date,train_no:trip.train_no,
      stationTrainCode:plan.train,seatType:seat,fromStationTelecode:plan.fromCode,toStationTelecode:plan.toCode,
      leftTicket:info.leftTicketStr,purpose_codes,train_location});
    if (cancellationLimit(queue)) return {status:'accountBlocked'};
    if (hasUnpaidNotice(queue)) return {status:'blocked'};
    if (!queue.status || queue.data?.op_2 !== 'false') return invalid('未能确认排队资格');
    // One passenger can request one position. Layout letters do not indicate live availability.
    const secondClassPair = rows.length === 2 && plan.seat === '二等座' && seat === 'O';
    let position = '';
    if ((rows.length === 1 || secondClassPair) && !plan.berths && check.data.canChooseSeats === 'Y' &&
        typeof check.data.choose_Seats === 'string' && check.data.choose_Seats.includes(seat) &&
        ['二等座','一等座','优选一等座','特等座','商务座'].includes(plan.seat)) {
      let layout = {O:'erdeng1',M:'yideng1',D:'yideng1',Q:'yideng1'}[seat];
      if (seat === 'P' || seat === '9') {
        const flags = (read('dw_flag') || '').split(',');
        const wide = /^(D759[78]|G89[5-9]|G900)$/.test(plan.train);
        layout = seat === '9' && flags[3] === 'S' ? 'shangwu1' : wide ? 'tedeng1selected' : 'tedeng1';
      }
      if (layout) {
        const block = html.split(/(?=<div\b[^>]*\bclass=["']sel-item["'])/i)
          .find(part => part.match(/^<div\b[^>]*\bid=["']([^"']+)["']/i)?.[1] === layout);
        const letters = block ? Array.from(block.matchAll(/\bid=["']1([A-F])["']/g), m => m[1]).join('') :
          layout === 'shangwu1' ? 'AF' : layout === 'tedeng1' ? 'ACF' : 'ACDF';
        if (secondClassPair) {
          if (letters.includes('D') && letters.includes('F')) position = '1D1F';
        } else {
          const letter = ['D','C','F','A'].find(x => letters.includes(x));
          if (letter) position = '1' + letter;
        }
      }
    }
    store.railHTTPOrder = {base, confirmation:{...base,...person,purpose_codes,train_location,
      key_check_isChange:info.key_check_isChange,leftTicketStr:info.leftTicketStr,choose_seats:position,
      seatDetailType,is_jy:'0',is_cj:'N',encryptedData:'',whatsSelect:'1',roomType:'00',dwAll:'N'}};
    return {status:'ready'};
  } catch {
    const code=lastResponse?.httpStatus;
    return invalid(stage+'失败'+(code>=300?'（HTTP '+code+'）':''));
  }
}
if (!state) return {status:'unknown'};
try {
  if (phase === 'confirm') {
    const fields = state.confirmation;
    if (!fields) return {status:'unknown'};
    delete state.confirmation;
    const reply = await send('confirmPassenger/confirmSingleForQueue', fields);
    if (cancellationLimit(reply)) return {status:'accountBlocked'};
    if (hasUnpaidNotice(reply) && reply.data?.submitStatus !== true) return {status:'blocked'};
    if (reply.data?.submitStatus===false && /请求过于频繁|请求太频繁/.test(notice(reply))) {
      const later=/^(?:您的)?请求(?:过于|太)频繁[，,。！! ]*请稍后重试[！!。]*$/.test(notice(reply));
      if(reply.status!==true || !later || ![undefined,true].includes(reply.data.retryable)) return {status:'rejected'};
      let retrySeconds=0;
      for(const raw of [lastResponse.retryAfter,reply.data.retryAfter,reply.retryAfter]){
        if(raw==null) continue;
        const value=String(raw).trim();
        let delay;
        if(/^\d+$/.test(value)) delay=Number(value);
        else if(/^[A-Za-z]{3}, .* GMT$/.test(value)) delay=Math.max(0,Math.ceil((Date.parse(value)-Date.now())/1000));
        if(!Number.isSafeInteger(delay) || delay>86400) return {status:'rejected'};
        retrySeconds=Math.max(retrySeconds,delay);
      }
      return {status:'rateLimited',retrySeconds};
    }
    if (reply.data?.submitStatus===false && reply.data?.retryable===true) return {status:'retryableRejection'};
    if (reply.data?.submitStatus===false) return {status:'rejected'};
    state.accepted = reply.status === true && reply.data?.submitStatus === true;
    return {status:state.accepted ? 'queued' : 'unknown'};
  }
  if (phase !== 'poll' || !state.accepted) return {status:'unknown'};
  const query = new URLSearchParams({random:Date.now(),tourFlag:'dc',...state.base});
  const reply = await send('confirmPassenger/queryOrderWaitTime?' + query);
  if (cancellationLimit(reply)) return {status:'accountBlocked'};
  if (!reply.status || !reply.data?.queryOrderWaitTimeStatus) return {status:'unknown'};
  const id = reply.data.orderId;
  if (!id) return {status:'waiting'};
  if (!/^[A-Za-z0-9_-]{1,64}$/.test(id)) return {status:'unknown'};
  state.orderID=id;
  const result = await send('confirmPassenger/resultOrderForDcQueue',{...state.base,orderSequence_no:id});
  if (cancellationLimit(result)) return {status:'accountBlocked'};
  return result.status && result.data?.submitStatus === true ? {status:'confirmed',orderID:id} : {status:'unknown',orderID:id};
} catch { return {status:'unknown',orderID:state.orderID}; }

};
const outcome=await run();
// Only a failed preparation can be repeated without an order receipt.
if(phase==='prepare' && outcome.status==='unverified' && lastResponse){
  const {reply,httpStatus,retryAfter}=lastResponse;
  const data=reply?.data;
  const failed=reply?.status===false || data?.submitStatus===false || data?.op_2==='true';
  if([429,502,503,504].includes(httpStatus) || (failed && data?.submitStatus!==true &&
     !hasUnpaidNotice(reply) && !cancellationLimit(reply) &&
     [undefined,null,0,'0','N'].includes(data?.ifShowPassCode) &&
     [reply?.retryable,data?.retryable].every(v=>v===undefined || v===true))){
    outcome.transient={code:httpStatus,message:notice(reply),
      waits:[retryAfter,reply?.retryAfter,data?.retryAfter].filter(v=>v!=null).map(String)};
  }
}
if(['unverified','rejected','rateLimited','retryableRejection','unknown','accountBlocked','blocked'].includes(outcome.status) && lastResponse?.stage) {
  const message=notice(lastResponse.reply);
  const stage=lastResponse.stage;
  if(outcome.status==='unverified') {
    if(['未能读取乘车人名单','未能确认预检通过','未能确认排队资格','请在铁路 12306 完成身份核验'].includes(outcome.reason))
      outcome.reason=stage+' · '+(message||outcome.reason);
  } else if(message) {
    outcome.detail=outcome.status==='accountBlocked' ? message : stage+' · '+message;
  }
}
return {...outcome,trace};

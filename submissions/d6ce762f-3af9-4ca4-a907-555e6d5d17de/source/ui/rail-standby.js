// A single explicitly selected standby itinerary. Never add extra trains or standing tickets.
let failureNotice;
const post = async (path, fields = {}) => {
  if (phase==='prepare' && typeof mayPrepare==='function' && !mayPrepare()) throw Error('stopped');
  const r = await fetch('/otn/' + path, {method:'POST',body:new URLSearchParams(fields)});
  if (!r.ok) throw Error();
  const reply = await r.json();
  const notices=x=>[x?.msg,x?.messages,x?.errMsg,x?.errorMsg,x?.message];
  const raw=[...notices(reply.data),...notices(reply)].flat().find(x=>typeof x==='string' && x.trim() && !/^(操作成功|成功|ok|success)[。!！]?$/i.test(x.trim()));
  if (reply.status !== true || !reply.data || raw) {
    let text=(raw||'').replace(/<a\s+href=["'][^"'<>]*["']\s*>([^<>]*)<\/a>/gi,'$1');
    if (text.length>512 || /<|>|https?:|cookie|token|allEncStr|passengerTicketStr|sessionId|[{}]/i.test(text)) text='';
    for(const name of plan.names) if(name) text=text.split(name).join('乘车人');
    failureNotice=text.replace(/[A-Za-z0-9_-]{7,}/g,'***').slice(0,160);
    throw Error(failureNotice);
  }
  return reply.data;
};
try {
  if (phase === 'prepare') {
    delete scope.pending;
    if (plan.allowStandby !== 'true' || !plan.ticket || !plan.code || !['360','60','30'].includes(plan.deadline)) throw Error();
    const list = {secretList:plan.ticket+'#'+plan.code+'|'};
    const face = await post('afterNate/chechFace',list);
    if (face.login_flag !== true || face.face_flag !== true) throw Error('请在铁路 12306 完成身份核验。');
    if ((await post('afterNate/submitOrderRequest',list)).flag !== true) throw Error('未能确认候补行程。');
    const passengers = (await post('confirmPassenger/getPassengerDTOs')).normal_passengers;
    const data = await post('afterNate/passengerInitApi');
    const trip = data.hbTrainList?.[0];
    if (data.hbTrainList?.length !== 1 || trip.station_train_code !== plan.train ||
        trip.from_station_telecode !== plan.fromCode || trip.to_station_telecode !== plan.toCode ||
        trip.seat_type_code !== plan.code || trip.train_date_str?.replace(/\D/g,'') !== plan.date.replace(/-/g,'') ||
        trip.start_time?.replace(':','') !== plan.departure.replace(':','')) throw Error('候补行程与选择不符。');
    if (String(data.if_check_slide_passcode) !== '0' || String(data.checkcode)==='94' || data.isLimitTran==='Y')
      throw Error('请在铁路 12306 完成候补核验。');
    if (!data.jzdhDiffSelect?.map(String).includes(plan.deadline)) throw Error('未能匹配所选兑现截止时间。');
    if (!plan.names.length || new Set(plan.names).size !== plan.names.length || plan.names.length > Number(data.hb_passenger_max_num || 19)) throw Error();
    const passengerInfo = plan.names.map((name,i)=>{
      const rows=passengers.filter(p=>p.passenger_name===name);
      const p=rows[0];
      const fare=plan.ticketTypes?.[i] ?? '1';
      if (rows.length!==1 || !['1','2'].includes(fare) || p.passenger_type!==(plan.rosterTypes?.[i] ?? '1') ||
          ![name,p.passenger_id_type_code,p.passenger_id_no,p.allEncStr].every(x=>x&&!/[#;]/.test(x)))
        throw Error('无法唯一核对可候补的乘车人。');
      return [fare,name,p.passenger_id_type_code,p.passenger_id_no,p.allEncStr,0].join('#')+';';
    }).join('');
    scope.pending={passengerInfo,jzParam:'',hbTrain:'',lkParam:'',sessionId:'',sig:'',scene:'nc_login',
      encryptedData:'',if_receive_wseat:'N',realize_limit_time_diff:plan.deadline,plans:'',
      tmp_train_date:'',tmp_train_time:'',add_train_flag:'N',add_train_seat_type_code:''};
    return {status:'ready'};
  }
  if (phase==='confirm' && scope.pending) {
    const fields=scope.pending;
    delete scope.pending;
    const data=await post('afterNate/confirmHB',fields);
    return {status:data.flag===true?'queued':'unknown'};
  }
  if (phase==='poll') {
    const data=await post('afterNate/queryQueue');
    if (data.isAsync!==true || data.flag!==true) return {status:'unknown'};
    if (String(data.status)==='1') return {status:'payment'};
    if (String(data.status)==='-1') return {status:'failed',error:'候补排队失败。'};
    return {status:'waiting'};
  }
  return {status:'unknown'};
} catch(e) {
  if (/取消次数过多.*不能继续受理/.test(e.message)) return {status:'accountBlocked',detail:e.message};
  return phase==='prepare'?{status:'failed',error:e.message || '候补核验未通过。'}:{status:'unknown',detail:failureNotice};
}

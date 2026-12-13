function matchReceiptOrder(data, orderID, plan) {
  if(!orderID || !plan.names.length || !Array.isArray(data?.orderDBList))return false;
  const orders=data.orderDBList.filter(o=>o.sequence_no===orderID);
  if(orders.length!==1 || orders[0].tickets?.length!==plan.names.length)return false;
  const remaining=new Set(plan.names);
  if(remaining.size!==plan.names.length)return false;
  return orders[0].tickets.every(t=>{
    const trip=t.stationTrainDTO;
    const expected=plan.ticketTypes?.[plan.names.indexOf(t.passengerDTO?.passenger_name)];
    if(expected && t.ticket_type_code != null && String(t.ticket_type_code)!==expected)return false;
    if(expected==='2' && t.ticket_type_code==null && !/儿童/.test(t.ticket_type_name||''))return false;
    if(expected==='1' && /儿童/.test(t.ticket_type_name||''))return false;
    return t.sequence_no===orderID && t.ticket_status_name==="待支付" && t.seat_type_name===plan.seat &&
      t.start_train_date_page?.slice(0,10)===plan.date && trip?.station_train_code===plan.train &&
      trip.from_station_name===plan.from && trip.to_station_name===plan.to &&
      remaining.delete(t.passengerDTO?.passenger_name);
  });
}

if(typeof module!=='undefined')module.exports={matchReceiptOrder};

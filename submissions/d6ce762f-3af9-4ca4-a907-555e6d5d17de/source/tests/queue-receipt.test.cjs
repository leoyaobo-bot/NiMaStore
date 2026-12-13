const test=require("node:test"),assert=require("node:assert/strict");
const {matchReceiptOrder}=require("../ui/rail-match.js");
test('同一回执只能匹配正确车次，拒绝旧单',()=>{
  const plan={train:'G547',date:'2026-12-13',from:'北京南',to:'上海虹桥',seat:'二等座',names:['示例']};
  const row=(id,train)=>({sequence_no:id,tickets:[{
    sequence_no:id,seat_type_name:plan.seat,ticket_status_name:'待支付',start_train_date_page:plan.date,
    passengerDTO:{passenger_name:plan.names[0]},stationTrainDTO:{station_train_code:train,from_station_name:plan.from,to_station_name:plan.to}
  }]});
  const list={orderDBList:[row('OTHER_TRAIN','G7'),row('OLD_ORDER','G547')]};
  assert.equal(matchReceiptOrder(list,'OTHER_TRAIN',plan),false);
  assert.equal(matchReceiptOrder(list,'OTHER_TRAIN',{...plan,train:'G7'}),true);
});


test('按姓名核对混合票种，回执乱序可接受，儿童错票种或缺票种保留核实',()=>{
  const plan={train:'G547',date:'2026-12-13',from:'北京南',to:'上海虹桥',seat:'二等座',names:['甲','乙'],ticketTypes:['1','2']};
  const tickets=['乙','甲'].map((name,i)=>({
    sequence_no:'A',seat_type_name:plan.seat,ticket_status_name:'待支付',start_train_date_page:plan.date,
    passengerDTO:{passenger_name:name},ticket_type_code:i?'1':'2',
    stationTrainDTO:{station_train_code:plan.train,from_station_name:plan.from,to_station_name:plan.to}
  }));
  const list={orderDBList:[{sequence_no:'A',tickets}]};
  assert.equal(matchReceiptOrder(list,'A',plan),true);
  tickets[0].ticket_type_code='1';
  assert.equal(matchReceiptOrder(list,'A',plan),false);
  delete tickets[0].ticket_type_code;
  assert.equal(matchReceiptOrder(list,'A',plan),false);
  tickets[0].ticket_type_name='儿童优惠票';
  assert.equal(matchReceiptOrder(list,'A',plan),true);
});

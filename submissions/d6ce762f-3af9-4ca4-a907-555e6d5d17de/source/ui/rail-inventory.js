// Runs only in the isolated script world of the signed-in railway session.
if (location.origin !== "https://kyfw.12306.cn") return {error:"请重新扫码登录。"};
const request = async (path, options = {}) => {
  const response = await fetch(path, {...options, cache:"no-store", redirect:"error",
    credentials:"same-origin", signal:AbortSignal.timeout(15000)});
  if (!response.ok) throw Object.assign(Error("铁路请求失败（HTTP "+response.status+"）。"),{httpStatus:response.status,retryAfter:response.headers?.get('Retry-After'),redirectKind:response.redirectKind});
  return response;
};
const notice=body=>{
  const raw=[body?.data?.errMsg,body?.data?.errorMsg,body?.data?.messages,body?.errorMsg,body?.errMsg,body?.data?.msg,body?.data?.message,body?.messages,body?.message,body?.msg]
    .flat().map(v=>typeof v==="string" ? v.replace(/<a\s+href=["'][^"'<>]*["']\s*>([^<>]*)<\/a>/gi,"$1") : v)
    .find(v=>typeof v==="string" && v.trim() && v.length<=512 && !/<|>|https?:|cookie|token|sessionId|allEncStr|[{}]/i.test(v));
  let msg=(raw||"").trim().replace(/[A-Za-z0-9_-]{7,}/g,"***");
  if(typeof names!=="undefined") for(const name of names) if(name) msg=msg.split(name).join("乘车人");
  return msg.slice(0,160);
};
if (operation === "checkUser") {
  try {
    const response=await request("/otn/login/checkUser",{method:"POST",body:new URLSearchParams()});
    const body=await response.json();
    if (body.status===true && typeof body.data?.flag==="boolean") return {loggedIn:body.data.flag};
  } catch {}
  return {error:"未能核实购票会话，请稍后再试。"};
}
if (operation === "query") {
  if (!globalThis.railInventoryPath) {
    const home = await request("/otn/leftTicket/init");
    const match = (await home.text()).match(/CLeftTicketUrl\s*=\s*['"](leftTicket\/query[A-Za-z]*)['"]/);
    if (!match) return {error:"未能读取余票查询入口。"};
    globalThis.railInventoryPath = "/otn/"+match[1];
  }
  const query = new URLSearchParams({"leftTicketDTO.train_date":date,"leftTicketDTO.from_station":from,
    "leftTicketDTO.to_station":to,purpose_codes:"ADULT"});
  try {
    const response = await request(globalThis.railInventoryPath+"?"+query, {headers:{Accept:"application/json"}});
    const result = await response.json();
    if (!result.status || !Array.isArray(result.data?.result)) {
      delete globalThis.railInventoryPath;
      return {error:notice(result)||"未能读取余票查询结果，请重新查询。"};
    }
    return {json:JSON.stringify(result)};
  } catch {
    delete globalThis.railInventoryPath;
    return {error:"未能获取铁路余票，请重新查询。"};
  }
}
if (!["draft","form"].includes(operation)) return {error:"未知操作。"};
const form=operation==="form";
const endpoint=form?"initDc":"submitOrderRequest";
const stage=form?"获取订单确认资料":"准备预订";
let status;
const result=(flag,values)=>({...values,trace:[endpoint+(status?" HTTP "+status:"")+" "+flag]});
const fail=(flag,message)=>result(flag,{error:stage+" · "+message});
try {
  const fields=form?{_json_att:""}:{secretStr:decodeURIComponent(ticket),train_date:date,
    back_train_date:new Date(Date.now()+8*3600000).toISOString().slice(0,10),tour_flag:"dc",
    purpose_codes:"ADULT",query_from_station_name:from,query_to_station_name:to};
  const response=await request(form?"/otn/confirmPassenger/initDc":"/otn/leftTicket/submitOrderRequest",
    {method:"POST",body:new URLSearchParams(fields)});
  status=response.status;
  const text=await response.text();
  if (!text.trim()) return fail("empty","铁路返回空响应（HTTP "+status+"）。");
  if (form && !text.trimStart().startsWith("{")) {
    if (!["globalRepeatSubmitToken","orderRequestDTO","ticketInfoForPassengerForm"].every(k=>text.includes(k)))
      return fail("missingFields","铁路响应缺少行程或提交凭据。");
    return result("received",{html:text});
  }
  let body;
  try { body=JSON.parse(text); } catch { return fail("invalid","无法解析铁路响应。"); }
  if (!form && body?.status===true && ["","N","Y","0"].includes(body.data)) return result("ready",{ready:true});
  const msg=notice(body);
  if (/未登录|重新登录/.test(msg)) return fail("login",msg+" 请重新扫码。");
  if (/余票不足|没有足够的票/.test(msg)) return result("soldOut",{soldOut:true,detail:msg.slice(0,160)});
  if (msg) {
    const failure=fail("notReady notice",msg.slice(0,160));
    if(body.status===false && [body.retryable,body.data?.retryable].every(v=>v===undefined || v===true))
      failure.transient={code:status,message:msg,
        waits:[response.headers?.get('Retry-After'),body.retryAfter,body.data?.retryAfter].filter(v=>v!=null).map(String)};
    return failure;
  }
  if (form) return fail("notReady","未能读取订单确认资料。");
  if (body?.status===false) return fail("notReady declined","预订准备未通过，未返回具体原因。");
  return fail("notReady unexpected","铁路返回的预订准备数据格式异常。");
} catch(error) {
  status=error.httpStatus || status;
  if (form && status===302) {
    const labels={login:"登录页",home:"首页",query:"查票页"};
    const kind=error.redirectKind;
    if(Object.hasOwn(labels,kind)) return result("redirect "+kind,{
      checkSession:true,error:"获取订单确认资料 · 铁路重定向至"+labels[kind]+"（HTTP 302）。"
    });
  }
  if (status>=300 && status<400) return fail("redirect","铁路返回重定向（HTTP "+status+"）。");
  if ([429,502,503,504].includes(status))
    return {...fail("httpError","铁路请求失败（HTTP "+status+"）。"),
      transient:{code:status,waits:error.retryAfter==null?[]:[String(error.retryAfter)]}};
  if (status) return fail("httpError","铁路请求失败（HTTP "+status+"）。");
  if (error.name==="TimeoutError" || /timed out|超时/i.test(String(error))) return fail("timeout","请求超时。");
  return fail("noResponse","未收到可读取的铁路响应。");
}

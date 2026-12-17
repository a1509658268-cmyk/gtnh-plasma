-- GTNH 2.9.2 / OpenOS. TPS card + adapter on Lapotronic Supercapacitor.
-- Read only. Optional argument: component address prefix.
local prefix=(...) or ""
local c,pc,event,u=require("component"),require("computer"),require("event"),require("unicode")
local g=c.gpu
local w,h=g.getResolution()
if w<64 or h<18 then print("需要至少 64 x 18，推荐二级以上屏幕和显卡") return end
local function call(a,k,...)
  if not a then return end
  local ok,v=pcall(c.invoke,a,k,...)
  if ok then return v end
end
-- Subtract decimal balances before conversion, even above 2^53 EU.
local function diff(a,b)
  if #a<#b or (#a==#b and a<b) then return -diff(b,a) end
  local s,borrow="",0
  for i=0,#a-1 do
    local d=a:byte(#a-i)-(i<#b and b:byte(#b-i) or 48)-borrow
    borrow=d<0 and 1 or 0
    s=tostring(d+10*borrow)..s
  end
  return tonumber(s)
end
local function parse(t)
  if type(t)~="table" then return end
  local x={}
  for _,line in pairs(t) do
    if type(line)=="string" then
      local s=line:gsub("§.","")
      local k,v=s:match("lapotronic_super_capacitor%.([%w_.]+)\\+(.+)")
      if not k then
        local label,value=s:match("^%s*(.-):%s*(.*)")
        if label then
          local key=({["EU IN"]="eu_in",["EU OUT"]="eu_out",["Total wireless EU"]="wireless_eu",
            ["Avg EU IN"]="avg_eu_in",["Avg EU OUT"]="avg_eu_out"})[label]
          if key and key:find("avg") then
            key=key..(value:find("5 minutes") and ".min5" or value:find("1 hour") and ".hour1" or ".sec")
          end
          k,v=key,value
        end
      end
      if k then
        v=v:gsub("%s*%(.*",""):gsub("%s*EU.*",""):gsub("[,%s']","")
        if k=="wireless_eu" then
          if v:match("^%d+$") then x.balance=v end
        elseif not x[k] then
          x[k]=tonumber(v) or v:match("^(%d.*)$")
        end
      end
    end
  end
  if x.eu_out or x["avg_eu_out.min5"] or x.balance then return x end
end
local hist,first,last={},1,0
local function sample(balance,t)
  local rates={}
  if not balance or (last>0 and t-hist[last].t>200) then hist,first,last={},1,0 end
  if not balance then return rates,0 end
  if last==0 or t>hist[last].t then
    last=last+1
    hist[last]={t=t,b=balance}
  end
  while first<last and hist[first+1].t<=t-72000 do
    hist[first]=nil
    first=first+1
  end
  local function at(age)
    local l,r=first,last-1
    if r<l or t-hist[l].t<age then return end
    while l<r do
      local mid=math.ceil((l+r)/2)
      if hist[mid].t<=t-age then l=mid else r=mid-1 end
    end
    local old=hist[l]
    return diff(old.b,balance)/(t-old.t)
  end
  rates[1],rates[2],rates[3]=at(0),at(6000),at(72000)
  return rates,(t-hist[first].t)/20
end
local units={"EU/t","ULV","LV","MV","HV","EV","IV","LuV","ZPM","UV","UHV","UEV","UIV","UMV","UXV","MAX","MAX+"}
-- GTValues.V in GregTech 5.09.54.277, including the non-power-of-two MAX.
local volts={1,8,32,128,512,2048,8192,32768,131072,524288,2097152,8388608,33554432,134217728,536870912,2147483640,8589934592}
local unit=1
local function switch(step)
  unit=(unit-1+step)%#units+1
end
local function fmt(n)
  if unit~=1 then
    local v=tonumber(n)
    if not v and type(n)=="string" then
      v=tonumber((n:gsub("x10%^","e"):gsub("×10%^","e")))
    end
    if not v then return "--" end
    local a=v/volts[unit]
    if a==0 then return "0 A" end
    if math.abs(a)<0.01 or math.abs(a)>=1e9 then return string.format("%.4g A",a) end
    return string.format("%.2f A",a)
  end
  if not n then return "--" end
  if type(n)=="string" then return n end
  if math.abs(n)<1e10 and n==math.floor(n) then return string.format("%.0f",n) end
  if math.abs(n)<1000 then return string.format("%.2f",n) end
  return string.format("%.5g",n)
end
local function tps(ms)
  if not ms or ms<0 then return "--" end
  return string.format("%.2f",1000/math.max(50,ms))
end
local card,devices,addr,scanAt=nil,{},nil,0
local names={}
local byId,byName={},{}
local function dim(id,key,zh)
  byId[id],byName[key]=zh,zh
end
dim(-1,"nether","下界")
dim(0,"overworld","主世界")
dim(1,"theend","末地")
dim(2,"spectre","幽灵维度")
dim(7,"twilightforest","暮色森林")
dim(25,"makemake","鸟神星")
dim(26,"overworldorbitstatic","地球空间站")
dim(27,"overworldorbit","地球空间站")
dim(28,"moon","月球")
dim(29,"mars","火星")
dim(30,"asteroids","小行星带")
dim(31,"centauribb","半人马Bb")
dim(32,"barnardac","巴纳德C")
dim(33,"kuiperbelt","柯伊伯带")
dim(34,"marsorbit","火星空间站")
dim(35,"europa","木卫二")
dim(36,"io","木卫一")
dim(37,"mercury","水星")
dim(38,"phobos","火卫一")
dim(39,"venus","金星")
dim(40,"deimos","火卫二")
dim(41,"enceladus","土卫二")
dim(42,"ceres","谷神星")
dim(43,"ganymede","木卫三")
dim(44,"titan","土卫六")
dim(45,"callisto","木卫四")
dim(46,"oberon","天卫四")
dim(47,"proteus","海卫八")
dim(48,"triton","海卫一")
dim(49,"pluto","冥王星")
dim(50,"outerlands","外域")
dim(51,"uranus","天王星")
dim(52,"uranusorbit","天王星空间站")
dim(53,"uranusorbitstatic","天王星空间站")
dim(55,"dreamworld","梦境世界")
dim(56,"torment","苦痛之地")
dim(60,"bedrock","基岩维度")
dim(63,"ross128ba","罗斯128ba")
dim(64,"ross128b","罗斯128b")
dim(70,"mirror","镜像世界")
dim(71,"jupiter","木星")
dim(72,"jupiterorbit","木星空间站")
dim(73,"jupiterorbitstatic","木星空间站")
dim(74,"neptune","海王星")
dim(75,"neptuneorbit","海王星空间站")
dim(76,"neptuneorbitstatic","海王星空间站")
dim(77,"saturn","土星")
dim(78,"saturnorbit","土星空间站")
dim(79,"saturnorbitstatic","土星空间站")
dim(80,"marsorbitstatic","火星空间站")
dim(81,"barnardae","巴纳德E")
dim(82,"barnardaf","巴纳德F")
dim(83,"haumea","妊神星")
dim(84,"vegab","织女一B")
dim(85,"tcetie","鲸鱼座T星E")
dim(86,"miranda","天卫五")
dim(87,"venusorbit","金星空间站")
dim(88,"venusorbitstatic","金星空间站")
dim(90,"neper","奈普尔")
dim(91,"maahes","马赫斯")
dim(92,"anubis","阿努比斯")
dim(93,"horus","荷鲁斯")
dim(94,"seth","赛特")
dim(95,"mehen","梅亨")
dim(100,"deepdark","深暗之地")
dim(112,"lastmillenium","末千年")
local aliases={thetwilightforest=7,thedeepdark=100,thelastmillenium=112,lastmillennium=112,
  theouterlands=50,["end"]=1,thenether=-1,iojupiter=36,ganymed=43,barnarda2=32,
  barnarda4=81,barnarda5=82,vega1=84,spacestationoverworld=27,earth=0}
local function translate(id,raw)
  if not raw or raw=="" then return byId[id] or "未知维度" end
  local key=raw:lower():gsub("§.",""):gsub("[%s%p]","")
  local n=key:match("^personalworld(%d+)$") or key:match("^personalspace(%d+)$")
  if n then return "个人空间 "..n end
  local station=key:match("^spacestation(%d*)$") or key:match("^spacestationoverworld(%d+)$")
  if station then return (byId[id] or "空间站").." "..station end
  if key:match("^mothership%d*$") then return "母舰 "..key:match("%d*$") end
  local simple=key:gsub("^planet",""):gsub("^moon(.+)","%1"):gsub("^dimension",""):gsub("name$","")
  local known=byName[key] or byName[simple] or byId[aliases[key] or aliases[simple]]
  if known then return known end
  if raw:find("[\128-\255]") then return raw end
  return byId[id] or raw
end
local function scan()
  devices={}
  card=c.list("tps_card",true)()
  for a,kind in c.list() do
    if a:sub(1,#prefix)==prefix and kind~="filesystem" then
      local ok,m=pcall(c.methods,a)
      if ok and m and m.getSensorInformation~=nil then
        if parse(call(a,"getSensorInformation")) then devices[#devices+1]=a end
      end
    end
  end
  table.sort(devices)
  local old=addr
  addr=devices[1]
  for _,a in ipairs(devices) do if a==old then addr=a end end
  if addr~=old then sample(nil,0) end
  scanAt=pc.uptime()+30
end
local bg,white,muted,cyan,green,gold,red=0x101924,0xEDF4FF,0x9FB2C8,0x54DAEF,0x69E5AC,0xFFCF70,0xFF897F
local cache={}
local function fit(s,n)
  s=tostring(s)
  if u.wlen(s)>n then s=u.wtrunc(s,n+1) end
  return s..string.rep(" ",math.max(0,n-u.wlen(s)))
end
local function line(y,s,color,b)
  b,color=b or bg,color or white
  local id=s..":"..color..":"..b
  if cache[y]==id then return end
  g.setBackground(b)
  g.setForeground(color)
  g.set(1,y,fit(" "..s,w))
  cache[y]=id
end
local page,rows=1,h-12
local function draw()
  if pc.uptime()>=scanAt then scan() end
  local x=parse(call(addr,"getSensorInformation")) or {}
  local r,age=sample(x.balance,math.floor(pc.uptime()*20+0.5))
  local ms=tonumber(call(card,"getOverallTickTime") or "")
  local dims=call(card,"getAllTickTimes")
  local list={}
  if type(dims)=="table" then
    for id,v in pairs(dims) do
      if tonumber(id) and tonumber(v) then list[#list+1]={id=tonumber(id),ms=tonumber(v)} end
    end
  end
  table.sort(list,function(a,b)
    if a.ms==b.ms then return a.id<b.id end
    return a.ms>b.ms
  end)
  local pages=math.max(1,math.ceil(#list/rows))
  page=(page-1)%pages+1
  line(1,"GTNH  2.9.2   /   电网与服务器监控     "..(addr and ("LSC "..addr:sub(1,8).."  共 "..#devices.." 台") or "未连接电容"),cyan,0x19344B)
  line(2,ms and ("服务器   "..tps(ms).." TPS      "..string.format("%.2f ms/t",ms).."      已加载维度 "..#list)
    or "服务器   未读取到 TPS，请检查 TPS 卡及服务器权限",ms and (ms>50 and red or green) or gold)
  local col=math.floor((w-16)/3)
  local function row(y,label,a,b,d,color)
    line(y,fit(label,15)..fit(a,col)..fit(b,col)..d,color)
  end
  row(3,unit==1 and "电力  EU/t" or units[unit].." 等效 A","当前","5 分钟平均","1 小时平均",muted)
  local function power(i,label,k,color)
    row(i,label,fmt(x[k]),fmt(x["avg_"..k..".min5"]),fmt(x["avg_"..k..".hour1"]),color)
  end
  power(4,"电容输入","eu_in",green)
  power(5,"电容输出","eu_out",white)
  row(6,"无线净耗电",fmt(r[1]),fmt(r[2]),fmt(r[3]),gold)
  line(7,x.balance and ("无线余额   "..x.balance.." EU") or
    (addr and "无线余额不可读，请检查电容主控和无线电网" or "用适配器紧贴超级电容主控，接入 OC 后按 R"),cyan)
  line(8,string.format("无线正值为净支出，负值为净充入    已采集 %02d:%02d",math.floor(age/60),math.floor(age%60)),muted)
  line(9,"维度负载    按每 tick 用时排序                 "..page.." / "..pages,cyan,0x19344B)
  line(10,fit("ID",10)..fit("维度",w-40)..fit("毫秒/t",14).."折算 TPS",muted)
  local budget=2
  for i=1,rows do
    local d=list[(page-1)*rows+i]
    if d then
      local id=d.id
      if not names[id] and budget>0 then
        local raw=call(card,"getNameForDim",id)
        names[id]=translate(id,raw)
        budget=budget-1
      end
      line(10+i,fit(id,10)..fit(names[id] or byId[id] or "...",w-40)..fit(string.format("%.3f",d.ms),14)..tps(d.ms),
        d.ms>50 and red or d.ms>=10 and gold or white)
    else line(10+i,i==1 and "暂无维度数据" or "",muted) end
  end
  line(h-1,"各维度共享服务器 TPS，折算值仅反映单维度负载",muted)
  line(h,"A/D 翻页  U UEV切换  B/V 换档  C 电容  R 重扫  Q 退出",cyan,0x19344B)
  return pages
end
local oldBg,oldFg=g.getBackground(),g.getForeground()
local ok,err=pcall(function()
  while true do
    draw()
    local deadline=pc.uptime()+1
    repeat
      local e,_,key,code=event.pull(math.max(0,deadline-pc.uptime()))
      if e=="interrupted" then return end
      if e=="key_down" then
        if code==16 or key==113 then return
        elseif code==30 or code==203 then page=page-1
        elseif code==32 or code==205 then page=page+1
        elseif code==22 or key==117 then unit=unit==12 and 1 or 12
        elseif code==47 or key==118 then switch(1)
        elseif code==48 or key==98 then switch(-1)
        elseif code==19 then scanAt=0 cache={}
        elseif code==46 and #devices>1 then
          for i,a in ipairs(devices) do
            if a==addr then addr=devices[i%#devices+1] break end
          end
          sample(nil,0)
        end
      elseif e=="component_removed" or e=="component_added" then scanAt=0
      elseif e=="touch" and code==3 then switch(1)
      elseif e=="touch" and code==h then page=page+1 end
    until not e or pc.uptime()>=deadline
  end
end)
g.setBackground(oldBg)
g.setForeground(oldFg)
require("term").clear()
if not ok and tostring(err)~="interrupted" then error(err,0) end

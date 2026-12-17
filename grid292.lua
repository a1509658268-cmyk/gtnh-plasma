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
          local key=({["EU Stored"]="eu_stored",["EU IN"]="eu_in",["EU OUT"]="eu_out",["Total wireless EU"]="wireless_eu",
            ["Avg EU IN"]="avg_eu_in",["Avg EU OUT"]="avg_eu_out"})[label]
          if key and key:find("avg") then
            key=key..(value:find("5 minutes") and ".min5" or value:find("1 hour") and ".hour1" or ".sec")
          end
          k,v=key,value
        end
      end
      if k then
        v=v:match("^[^\\]*"):gsub("%s*%(.*",""):gsub("%s*EU.*",""):gsub("[,%s']","")
        if k=="eu_stored" then
          if v:match("^%d+$") then x.stored=v end
        elseif k=="wireless_eu" then
          if v:match("^%d+$") then x.balance=v end
        elseif not x[k] then
          x[k]=tonumber(v) or v:match("^(%d.*)$")
        end
      end
    end
  end
  if x.eu_out or x["avg_eu_out.min5"] or x.balance then return x end
end
-- LSС rebalances at 6000 ticks. Wireless hatches refill every 2000 ticks.
-- Track transfer events separately from the 100-tick physical output estimate.
local details,instant=false,false
local bins,first,last,prev,wireSum,netSum,flow,mark,skipped,start
local gaps,missing,events,lastDebit
local function reset()
  gaps,missing,events,lastDebit=0,false,{},nil
  bins,first,last,prev,wireSum,netSum,flow,mark,skipped,start={},1,0,nil,0,0,nil,nil,0,nil
end
reset()
local function sample(x,t)
  local r={}
  local b=x and x.balance
  local out=x and tonumber(x["avg_eu_out.sec"])
  local input=x and tonumber(x["avg_eu_in.sec"])
  if not b or not out then missing=true end
  if not b or not out or (prev and t<=prev.t) then
    return r,start and math.max(0,t-start)/20 or 0
  end
  local now={t=t,b=b,out=out,input=input,stored=x.stored}
  local function save(at)
    last=last+1
    bins[last]={t=at or t,w=wireSum,n=netSum,bad=skipped,gap=gaps}
  end
  if not prev then
    missing=false
    prev,start=now,t
    save()
    return r,0
  end
  local dt=t-prev.t
  local gap=missing or dt>=100
  missing=false
  if gap then mark=nil end
  local gain=gap and 0 or diff(b,prev.b)
  local drop=now.stored and prev.stored and diff(prev.stored,now.stored)
  local rise=(out-prev.out)*100
  local back=input and prev.input and (input-prev.input)*100 or 0
  local transfer,uncertain=0,false
  if mark and t-mark.t>=100 then mark=nil end
  -- A debit can mask a simultaneous upload. Check the capacitor drop too.
  local function matches(step,delta)
    return delta and delta>0 and step>0 and math.abs(step-delta)<=step*0.25+100
  end
  -- A rise in the rolling output also includes changes in physical load.
  -- Never turn that rise alone into a wireless debit.
  local scheduled=lastDebit and math.abs(t-lastDebit-2000)<60
  if not gap and not mark then
    if gain<0 and back>0 and ((drop and matches(back,-drop)) or matches(back,-gain)) then
      -- A reverse transfer slightly larger than the debit used to charge
      -- the entire refill as wireless consumption.
      transfer=-back
      uncertain=not (drop and matches(back,-drop)) or back > -gain+100
      mark={t=t}
    elseif rise>0 and (gain>0 or (matches(rise,drop) and
        (gain<0 or scheduled) and (rise>prev.out*100 or (flow and math.abs(t-flow.t-6000)<60)))) then
      transfer=rise
      mark={t=t,base=prev.out}
      -- Require corroboration for a residual attributed to simultaneous use.
      if rise>gain+100 and gain>=0 then
        local residual=rise-gain
        uncertain=not matches(rise,drop) or
          (not scheduled and math.abs(drop-rise)>math.max(100,residual*0.5))
      end
    elseif gain<0 and drop and matches(-gain,-drop) and back>0 then
      uncertain=true
    end
  end
  -- Until the 100-tick spike expires, use the last clean wired reading.
  local direct=mark and mark.base or out
  local used=transfer-gain
  if used<0 and used>=-100 and transfer>0 then used=0 end
  local bad=uncertain or used<0
  if transfer~=0 or gain~=0 then
    local entry={amount=transfer,gain=gain,used=used,t=t,bad=bad}
    if transfer~=0 or gain>0 then flow=entry end
    if not bad and used>0 then lastDebit=t end
    table.insert(events,1,entry)
    if #events>64 then table.remove(events) end
  end
  -- Save both edges so a moving cutoff excludes only the overlapping ticks.
  if gap or bad then
    if bins[last].t<prev.t then save(prev.t) end
    skipped=skipped+dt
    if gap then gaps=gaps+dt end
  else
    netSum=netSum+used
  end
  if not gap then wireSum=wireSum+direct*dt end
  prev=now
  -- Keep sparse checkpoints and both sides of each network event.
  if gap or t-bins[last].t>=100 or gain~=0 or transfer~=0 then save() end
  while first<last and bins[first+1].t<=t-72000 do
    bins[first]=nil
    first=first+1
  end
  local function window(age)
    local cutoff=t-age
    if cutoff<start then return end
    local l,r=first,last
    while l<r do
      local mid=math.ceil((l+r)/2)
      if bins[mid].t<=cutoff then l=mid else r=mid-1 end
    end
    local old,nextBin=bins[l],bins[l+1] or {w=wireSum,t=t,bad=skipped,gap=gaps}
    local fraction=(cutoff-old.t)/(nextBin.t-old.t)
    local base=old.w+(nextBin.w-old.w)*fraction
    local missed=skipped-old.bad-math.floor((nextBin.bad-old.bad)*fraction+0.5)
    local offline=gaps-old.gap-math.floor((nextBin.gap-old.gap)*fraction+0.5)
    if offline>=age then return {partial=true} end
    local w=(wireSum-base)/(age-offline)
    if missed>=age then return {nil,w,nil,partial=true} end
    local n=(netSum-old.n)/(age-missed)
    return {w+n,w,n,partial=missed>0,ticks=age-missed}
  end
  if not gap then r[1]=window(instant and dt or math.min(2000,t-start)) end
  r[2],r[3]=window(6000),window(72000)
  return r,(t-start)/20
end
local units={"EU/t","ULV","LV","MV","HV","EV","IV","LuV","ZPM","UV","UHV","UEV","UIV","UMV","UXV","MAX","MAX+"}
-- GTValues.V in GregTech 5.09.54.277, including the non-power-of-two MAX.
local volts={1,8,32,128,512,2048,8192,32768,131072,524288,2097152,8388608,33554432,134217728,536870912,2147483640,8589934592}
local unit=1
local function switch(step)
  unit=(unit-1+step)%#units+1
end
local function energy(n)
  if math.abs(n)<1e12 then return string.format("%.0f",n) end
  return string.format("%.7g",n)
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
local source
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
  if addr and addr~=source then source=addr reset() end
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
  local tick=math.floor(pc.uptime()*20+0.5)
  local r,age=sample(x,tick)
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
  local partial=false
  local function title(i,label)
    if r[i] and r[i].partial then partial=true return label.."*" end
    return label
  end
  if not details then row(3,unit==1 and "电力  EU/t" or units[unit].." 等效 A",title(1,instant and "当前" or "近100秒"),title(2,"5 分钟平均"),title(3,"1 小时平均"),muted) end
  local function power(i,label,color)
    local function value(j) return fmt(r[j] and r[j][i]) end
    row(i+3,label,value(1),value(2),value(3),color)
  end
  if details then
    line(3,"无线结算明细   /   电量单位 EU",muted)
    line(4,"最近转账估算    "..(flow and (flow.amount==0 and "未识别来源" or flow.amount>0 and "电容转入无线" or "无线回充电容") or "等待转账"),green)
    line(5,flow and ("转入无线 "..energy(flow.amount).."    余额变化 "..energy(flow.gain)) or "尚未识别到转账",white)
    line(6,flow and ("同期无线消耗 "..(not flow.bad and (energy(flow.used).." EU") or "无法拆分，已跳过")) or "按 T 返回耗电",gold)
  else
    power(1,"总耗电",green)
    power(2,"电容直供",white)
    power(3,"无线耗电",gold)
  end
  line(7,x.balance and ("无线余额   "..x.balance.." EU") or
    (addr and "无线余额不可读，请检查电容主控和无线电网" or "用适配器紧贴超级电容主控，接入 OC 后按 R"),cyan)
  local hint=partial and "*已跳过异常" or not r[1] and "等待采样" or not r[1][1] and "未识别充电" or not instant and age<100 and "未满100秒" or "估算"
  line(8,string.format("%s   已采集 %02d:%02d   I 实时/均值  T 转账明细",hint,math.floor(age/60),math.floor(age%60)),muted)
  if details then
    local bills={}
    for _,e in ipairs(events) do
      if tick-e.t<6000 then bills[#bills+1]=e end
    end
    table.sort(bills,function(a,b)
      if a.bad~=b.bad then return not a.bad end
      return a.used>b.used
    end)
    local denom=r[2] and r[2].ticks
    line(9,"近5分钟无线记录  /  按计入电量排序    最近64笔",cyan,0x19344B)
    local wid=math.floor((w-11)/3)
    local function bill(i,k,a,b,d,color)
      line(i,fit(k,10)..fit(a,wid)..fit(b,wid)..d,color)
    end
    bill(10,"时间","余额变化 EU","计入 EU","均值贡献",muted)
    for i=1,rows do
      local e=bills[i]
      if e then
        bill(10+i,math.floor((tick-e.t)/20).."秒前",energy(e.gain),e.bad and "跳过" or energy(e.used),
          e.bad and "--" or denom and fmt(e.used/denom) or "未满5分钟",e.bad and gold or white)
      else line(10+i,i==1 and "尚无记录" or "",muted) end
    end
    line(h-1,"贡献单位 "..(unit==1 and "EU/t" or units[unit].." A").."   T 返回监控",muted)
    line(h,"U UEV切换  B/V 换档  Q 退出",cyan,0x19344B)
    return pages
  end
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
        elseif code==23 then instant=not instant
        elseif code==20 then details=not details
        elseif code==19 then scanAt=0 cache={}
        elseif code==46 and #devices>1 then
          for i,a in ipairs(devices) do
            if a==addr then addr=devices[i%#devices+1] source=addr break end
          end
          reset()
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

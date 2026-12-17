-- Lua 5.2，隔离文件系统与硬件，直接运行生产函数
local src=assert(io.open('plasma_manager.lua')):read('*a')
assert(load(src))
local files={['/home/plasma_manager.cfg']='plasma.helium\t2000\t1000\t1\t旧名称\n#priority=plasma.helium=8\n'}
local fs={exists=function(p)return files[p]~=nil end,
  remove=function(p)files[p]=nil;return true end,
  rename=function(a,b)files[b],files[a]=files[a],nil;return true end}
local full=false
local disk={open=function(p,m)
  if m=='r' then
    if not files[p] then return nil end
    return {read=function()return files[p] end,lines=function() return files[p]:gmatch('[^\n]+') end, close=function()end}
  end
  if full then return nil end
  files[p]=''
  return {write=function(self,s) files[p]=files[p]..s;return true end,
    flush=function()return true end,close=function()return true end}
end}
local function chars(s)
  local t={}
  for ch in s:gmatch('[%z\1-\127\194-\244][\128-\191]*') do t[#t+1]=ch end
  return t
end
local u={len=function(s)return #chars(s) end,sub=function(s,i,j)return table.concat(chars(s),'',i,j) end,
  wlen=function(s)local w=0;for _,ch in ipairs(chars(s))do w=w+(#ch>1 and 2 or 1)end;return w end}
local W,H,cells,words
local function empty()end
local gpu={setForeground=empty,setBackground=empty,fill=function(x,y,w,h)
  assert(x>0 and y>0 and x+w-1<=W and y+h-1<=H)
end,set=function(x,y,s)
  assert(x>0 and y>0 and y<=H and x+u.wlen(s)-1<=W,s)
  words[s]={x,y}
  for k=x,x+u.wlen(s)-1 do local key=y*W+k
    assert(not cells[key],'overlap '..s);cells[key]=true end
end}
local time,down,orders=0,false,{}
local fluids={{name='plasma.helium',size=0,isCraftable=true},
  {name='plasma.iron',amount=100,isCraftable=true},
  {name='plasma.tin',size=3e12,isCraftable=true},
  {name='plasma.lead',label='铅等离子体',size=0,isCraftable=true},
  {name='plasma.gold',size=42,isCraftable=true},
  {name='plasma.helium_3',size=0,isCraftable=true},
  {name='exciteddtcc',size=0,isCraftable=true}}
local me={getCpus=function()return {{busy=false},{busy=false}} end,address='abc',getStoredPower=function()return 100 end,
  getFluidsInNetwork=function()assert(not down); return fluids end,
  getFluidInNetwork=function()return nil end,
  getCraftable=function(filter,kind)
    assert(kind=='fluid')
    if filter.name=='plasma.boron' then return nil end
    return {request=function(n)
      local h={name=filter.name,n=n}
      assert(files['/home/plasma_manager.cfg']:find('#pending='..h.name,1,true))
      h.hasFailed=function()return h.failed,h.reason or 'request failed (missing resources?)' end
      h.isComputing=function()return false end
      h.isCanceled=function()return h.cancel end
      h.isDone=function()return h.done end
      orders[#orders+1]=h;return h
    end}
  end}
package.loaded.component={gpu=gpu,type=function()return 'me_interface' end,
  list=function(k)local sent=false;return function()if not sent and k=='me_interface' then sent=true;return 'abc' end end end,
  proxy=function()return me end}
package.loaded.computer={uptime=function()return time end}
package.loaded.unicode=u
package.loaded.keyboard={keys={}}
package.loaded.event={}
package.loaded.term={}
package.loaded.filesystem=fs
local prefix=assert(src:match('^(.-)local oldWidth,oldHeight'))
local function run(code)
  local env=setmetatable({io=disk,me=me,orders=orders,fluids=fluids,
    tick=function(t,d)time=t;down=d end,block=function(v)full=v end,
    screen=function(w,h) W,H,cells,words=w,h,{},{};return words end},{__index=_G})
  assert(load(prefix..code,'tests','t',env))()
end
run([=[
init();poll()
assert(online and #rules==32 and rules[16].stock==3e12)
assert(byName['plasma.lead'].label=='铅等离子体' and byName['plasma.lead'].craft)
assert(not byName['plasma.helium_3'] and not byName['plasma.gold'] and byName['plasma.fermium'])
assert(not rules[18].craft and not rules[17].enabled)
assert(validId('silane-nitrogen plasma mixture'))
for i,r in ipairs(rules) do assert(r.label~='其他流体' and (i<=16 or not r.index)) end
width,height=160,50;screen(width,height);draw()
input('touch',128,2);screen(width,height);draw()
assert(filtered and page==2)
input('touch',2,5);assert(selected==byName['plasma.lead'])
filtered=false;page=1;selected=rules[1]
assert(rules[1].priority==8 and rules[1].batch==1000)
assert(rules[3].craft and rules[3].stock==0 and not rules[7].craft)
assert(parseAmount('1.5K')==1500 and parseAmount('2m')==2e6 and parseAmount('3G')==3e9 and parseAmount('1T')==1e12)
assert(trim('氦铁A',3)=='氦')
for _,wh in ipairs({{72,25},{80,25},{106,33},{160,50}}) do
  width,height=wh[1],wh[2]
  for i=1,18 do page=i;screen(width,height);draw() end
  page=1;edit={key='batch',text='1T'};screen(width,height);draw();edit=nil
end
local labels=screen(width,height);draw()
input('touch',42,5);assert(selected==rules[5])
input('touch',2,height-4);assert(edit.key=='minimum')
edit.text='2M';accept();assert(selected.minimum==2e6)
for i=2,3 do local r=rules[i];r.enabled=true;r.minimum=10000;r.batch=500 end
rules[3].priority=9;running=true;poll();poll()
assert(#orders==2 and orders[1].name=='plasma.calcium' and orders[2].n==1000)
orders[1].reason='request failed (Exception)';orders[1].failed=true;orders[2].done=true
tick(5,true);poll();assert(not online and count()==2)
fluids[1].size=2000;tick(10,false);poll();assert(online and #orders==3 and orders[3].name=='plasma.iron')
assert(rules[3].issue=='失败' and rules[1].issue=='完成')
manual=rules[3];poll()
assert(notice:find('冷却中') and notice:find('30'),notice)
assert(rules[3].detail:find('异常'))
assert(failureReason('request failed (missing resources)'):find('资源'))
me.getCpus=function() return {{busy=true,cpu={finalOutput=function()return {name='unrelated'} end}},{busy=false}} end
assert(cpuInfo(me):find('1/2'))
me.getCpus=function()return {{busy=false},{busy=false}} end
fluids[1].size=0;orders[3].cancel=true;tick(15,false);poll();assert(#orders==4 and rules[2].issue=='取消')
]=])
run([=[
init();poll();assert(pending['plasma.helium'] and not rules[1].handle)
assert(rules[5].minimum==2e6 and rules[3].priority==9)
local n=#orders;poll();assert(#orders==n)
me.getCpus=function()return {{busy=false},{busy=false},{busy=false}} end
running=false;limit=10;manual=rules[5];rules[5].batch=123;block(true);poll()
assert(#orders==n and saveFailed);block(false);manual=rules[5];poll();assert(#orders==n+1)
]=])
print('PASS stock, zero patterns, units, UI x4, touch, priority, concurrency, recovery, restart, disk, manual')

files['/home/plasma_manager.cfg']=''
orders={}
run([=[
init();poll()
local function tap(label)
  local labels=screen(width,height);draw()
  local pt=assert(labels['['..label..']'],label)
  input('touch',pt[1],pt[2])
end
for _,wh in ipairs({{72,25},{80,25},{106,33},{160,50}}) do
  width,height=wh[1],wh[2]
  tap('全体下限');edit.text='100M';tap('保存');tap('取消')
  assert(rules[1].minimum==0)
end
tap('全体下限');edit.text='100M';tap('保存');tap('确认')
tap('全体每单');edit.text='1.5K';tap('保存');tap('确认')
for i=1,16 do assert(rules[i].minimum==1e8 and rules[i].batch==1500 and not rules[i].enabled) end
assert(rules[17].minimum==0 and rules[17].batch==0)
selected=rules[2];tap('库存下限 100M');edit.text='2M';accept()
tap('单次下单量 1.5K');edit.text='250L';accept()
assert(rules[2].batch==250 and rules[1].batch==1500 and rules[1].minimum==1e8)
rules[2].priority=999
for i=1,2 do rules[i].enabled=true end
limit=1;running=true;poll()
assert(#orders==1 and orders[1].name=='plasma.helium')
orders[1].isDone=function() fluids[1].size=1500;return true end
tick(20,false);poll()
assert(#orders==2 and orders[2].name=='plasma.iron' and orders[2].n==250)
orders[2].done=true;fluids[2].amount=350;tick(25,false);poll()
assert(#orders==3 and orders[3].name=='plasma.iron')
]=])
run([=[
init();assert(rules[1].minimum==1e8 and rules[2].minimum==2e6 and rules[2].batch==250)
]=])
print('PASS bulk editing, cancel, individual overrides, lowest after completion, restart')
files['/home/plasma_manager.cfg']=''
orders={}
run([=[
init()
local r=rules[2]
r.batch=1000000;r.minimum=100000000;r.enabled=true
limit=1;running=true;tick(100,false);poll()
for i,n in ipairs({1000000,1000000,500000,250000,125000}) do
  assert(#orders==i and orders[i].n==n,'wrong retry amount '..i)
  orders[i].failed=true
  tick(100+i*5,false);poll()
  assert(cooldown(r)==(i==5 and 30 or 2),'wrong cooldown '..i)
  poll();assert(#orders==i and r.batch==1000000)
  tick(102+i*5,false);poll()
end
tick(155,false);poll();assert(orders[6].n==1000000)
orders[6].failed=true;tick(160,false);poll()
running=false;tick(163,false);poll();assert(#orders==6)
manual=r;poll();assert(orders[7].n==1000000)
orders[7].failed=true;poll();assert(cooldown(r)==30)
running=true;tick(200,false);poll();orders[8].failed=true;poll()
tick(203,false);poll();orders[9].failed=true;poll()
tick(206,false);poll();assert(orders[10].n==500000)
fluids[2].amount=fluids[2].amount+500000;orders[10].done=true;poll();assert(orders[11].n==1000000)
orders[11].failed=true;poll();tick(210,false);fluids[2].amount=r.minimum;poll()
assert(#orders==11 and not r.retryAmount)
]=])
print('PASS adaptive retries, pause, manual, reset, target reached')
files['/home/plasma_manager.cfg']=''
orders={}
run([=[
init()
local r=rules[2]
r.batch=1000000;r.minimum=100000000;r.enabled=true
fluids[2].amount=6935096
limit=1;running=true;tick(300,false);poll()
local completed=0
for i=1,600 do
  local h=r.handle
  if h then
    if h.n>500000 then h.failed=true
    else
      assert(h.n==500000)
      h.done=true
      completed=completed+1
      fluids[2].amount=fluids[2].amount+h.n
    end
  end
  tick(300+i*5,false);poll()
  if r.retryAmount then tick(302+i*5,false);poll() end
  if r.stock>=r.minimum then break end
end
assert(completed==187 and r.stock==100435096 and not r.handle)
local n=#orders;poll();assert(#orders==n and r.minimum==100000000 and r.batch==1000000)
print('PASS 187 half batches: 6935096 -> 100435096; stopped')
]=])
files['/home/plasma_manager.cfg']=''
orders={}
run([=[
init()
local r=rules[7]
r.minimum=100000000;r.batch=10000000;r.enabled=true
fluids[2].amount=100
me.getCraftable=function(filter,kind)
  return {request=function(n)
    local h={hasFailed=function()return false end,isComputing=function()return false end,
      isCanceled=function()return false end,isDone=function()return false end}
    orders[#orders+1]=h;return h
  end}
end
local cpu={finalOutput=function()return {name='plasma.boron'} end}
me.getCpus=function()return {{busy=true,cpu=cpu},{busy=false}} end
running=true;tick(5000,false);poll();manual=r;poll()
assert(#orders==0,'duplicate while another CPU produces boron')
cpu.finalOutput=function()return nil,'No crafting monitor' end
cpu.activeItems=function()return {{name='plasma.boron'}} end
cpu.pendingItems=function()return {} end
poll();assert(#orders==0)
cpu.pendingItems=cpu.activeItems;cpu.activeItems=function()return {} end
poll();assert(#orders==0)
cpu.pendingItems=function()error('offline')end;poll();assert(#orders==0)
me.getCpus=function()return {{busy=false}} end
poll();poll();assert(#orders==1)
orders[1].isDone=function()return true end
poll();tick(5010,false);poll();assert(#orders==1 and pending[r.name])
fluids[#fluids+1]={name='plasma.boron',size=10000000,isCraftable=true}
poll();assert(#orders==2)
orders[2].isDone=function()return true,'no link' end
poll();poll();assert(#orders==2 and pending[r.name] and not r.handle)
]=])
run([=[
init()
local r=rules[2]
pending[r.name]=true
r.handle={hasFailed=function()return true,'no link' end}
observe(r,100)
assert(pending[r.name] and not r.handle and r.issue=='待核对')
]=])
print('PASS CPU deduplication, unknown CPU, stock delay, missing link')
files['/home/plasma_manager.cfg']='#auto=1\n#limit=2\n'
orders={}
run([=[
init()
local function busy(name)
  return {busy=true,cpu={finalOutput=function()return {name=name} end}}
end
local a=busy('plasma.boron')
local free={busy=false}
local cpus={a,a,a,a,a,a,free,free}
me.getCpus=function()return cpus end
for i=1,16 do local r=rules[i];r.minimum=1e9;r.batch=1e7;r.enabled=true end
me.getCraftable=function()
  return {request=function()
    local h={hasFailed=function()return false end,isComputing=function()return false end,
      isCanceled=function()return false end,isDone=function()return false end}
    orders[#orders+1]=h;return h
  end}
end
local resumed=running
running=true
for i=1,10 do poll() end
manual=rules[2];poll()
assert(#orders==0,'six busy boron CPUs leaked extra orders: '..#orders)
assert(not resumed and count()==6)
cpus={a,free,free};poll();poll();assert(#orders==1 and count()==2)
local name
for _,r in ipairs(rules) do if r.handle then name=r.name end end
cpus={a,busy(name),free};poll();assert(count()==2 and #orders==1)
limit=1;poll();assert(count()==2 and #orders==1)
cpus={free,free};poll();assert(count()==1 and #orders==1)
limit=2;cpus={busy('other'),free};poll();assert(#orders==1)
running=false;width,height=160,50;screen(width,height);draw()
input('touch',2,3);assert(not allCPUs and count()==1)
cpus={a,a,free};poll();assert(count()==3)
screen(width,height);draw();input('touch',2,3);assert(allCPUs)
running=true
cpus={free};poll();assert(#orders==1)
cpus={free,free};poll();assert(#orders==2 and count()==2)
for i=1,50 do poll() end
assert(#orders==2)
]=])
print('PASS cap: six duplicate CPUs, startup, manual, delayed visibility, lower cap, no free CPU')
files['/home/plasma_manager.cfg']='#guardAuto=1\n'
run([=[
init();assert(not running and not grow)
local a,b,c=rules[1],rules[2],rules[3]
a.enabled=true;b.enabled=true
a.minimum=100;b.minimum=150;c.minimum=10
a.stock=100;b.stock=149
snapshot={busy={},free=2}
running=true;grow=true;increment=75;ceiling=200
raiseTargets(0);assert(a.minimum==100)
b.stock=300;pending[a.name]=true;raiseTargets(0);assert(a.minimum==100)
pending[a.name]=nil;raiseTargets(0);assert(a.minimum==175 and b.minimum==200 and c.minimum==10)
a.stock=400;raiseTargets(10);assert(a.minimum==175)
raiseTargets(60);assert(a.minimum==200 and b.minimum==200)
local calls=0
local function cpu(id)
 return {busy=true,cpu={isBusy=function()return true end,finalOutput=function()return {name=id} end,
   cancel=function()calls=calls+1;return true end}}
end
local switched=cpu('plasma.iron')
me.getCpus=function()return {cpu('plasma.boron'),cpu('plasma.boron'),switched,cpu('exciteddtcc'),cpu('plasma.lead'),{busy=true,cpu={}}} end
previewCancel();assert(not running and #confirm.targets==3 and confirm.unknown==1 and calls==0)
switched.cpu.finalOutput=function()return {name='other'} end
width,height=72,25;local labels=screen(width,height);draw()
local pt=labels['[确认]'];input('touch',pt[1],pt[2]);assert(calls==2 and not running)
]=])
run([=[
init();assert(not running and grow and increment==75 and ceiling==200 and rules[1].minimum==200)
]=])
print('PASS growth, cap, persistence, guarded cancellation and changed output')
files['/home/plasma_manager.cfg']='#pending=plasma.boron\n#pending=plasma.silver\n#limit=2\n#scope=plasma\n'
orders={}
run([=[
init();tick(7000,false)
local function busy(id)
  return {busy=true,cpu={finalOutput=function()return {name=id} end}}
end
local b,s=busy('plasma.boron'),busy('plasma.silver')
local free={busy=false}
local cpus={b,s,free,free}
me.getCpus=function()return cpus end
local boron,silver=rules[7],rules[11]
poll()
local used,held=occupancy()
assert(used==2 and held==0,'2 live + 2 matching saved locks counted as '..used)
assert(status(boron)=='在制' and status(silver)=='在制')
width,height=160,50;local labels=screen(width,height);draw()
assert(labels['并行 2/2'])
cpus={b,b,free,free};poll()
used,held=occupancy();assert(used==3 and held==1)
labels=screen(width,height);draw();assert(labels['并行 2/2'])
cpus={b,s,free};poll()
cpus={{busy=true,cpu={finalOutput=function()error('offline')end}},free}
poll();assert(snapshot.unknown==1 and count()==2)
cpus={s,free,free}
fluids[#fluids].size=fluids[#fluids].size+1000
tick(7010,false);poll();assert(count()==2)
tick(7016,false);poll();assert(count()==1 and not pending[boron.name] and pending[silver.name])
cpus={free,free};tick(7020,false);poll();tick(7030,false);poll()
assert(count()==1 and pending[silver.name] and #orders==0)
tick(7040,false);poll();assert(count()==0 and pending[silver.name] and silver.released)
me.getCraftable=function() return {request=function() orders[1]={};return orders[1] end} end
local calcium=rules[3];calcium.enabled=true;calcium.minimum=1e8;calcium.batch=10000000
running=true;poll();assert(#orders==1 and calcium.handle and not silver.handle)
]=])
files['/home/plasma_manager.cfg']='#pending=plasma.boron\n#pending=plasma.silver\n#run8=1\n#limit=2\n#scope=plasma\n'
run([=[
init();assert(not running)
me.getCpus=function()return {{busy=false},{busy=false}} end
for i=0,3 do tick(8000+i*5,false);poll() end
assert(count()==0 and pending['plasma.boron'] and pending['plasma.silver'])
for i=4,6 do tick(8000+i*5,false);poll() end
assert(not next(pending))
]=])
print('PASS 0 active and 2 restored locks cleared after confirmation')
print('PASS two live plus two locks, distinct jobs, delayed settlement, no duplicate')
files['/home/plasma_manager.cfg']='plasma.lead\t98765\t1234\t1\t其他流体\n#priority=plasma.lead=6\n'
run([=[
init()
local r=byName['plasma.lead']
assert(#rules==32 and r.label=='铅等离子体' and r.minimum==98765 and r.batch==1234 and r.enabled and r.priority==6)
assert(writeConfig())
]=])
files['/home/plasma_manager.cfg']=files['/home/plasma_manager.cfg']..'plasma.gold\t100\t50\t1\t旧配置\n#pending=plasma.gold\n#priority=plasma.gold=9\n'
run([=[
init();poll()
assert(#rules==32 and not byName['plasma.gold'] and not pending['plasma.gold'] and byName['plasma.lead'].batch==1234)
assert(writeConfig())
]=])
assert(files['/home/plasma_manager.cfg']:find('plasma.gold\t100\t50\t1',1,true))
print('PASS 31 fusion outputs, excluded patterns, archived config and locks')
files['/home/plasma_manager.cfg']=''
run([=[
init()
local z,lead=rules[10],byName['plasma.lead']
local free={busy=false}
local cpus={free,free}
me.getCpus=function()return cpus end
me.getFluidsInNetwork=function()
  return {{name=z.name,size=671631000,isCraftable=true},{name=lead.name,size=0,isCraftable=true}}
end
local sent=0
me.getCraftable=function(filter)return {request=function()
  sent=sent+1;assert(filter.name==lead.name);return {isComputing=function()return true end,hasFailed=function()return false end}
end}end
running=true;grow=true;increment=1e7;ceiling=1e9
z.enabled=true;z.minimum=661e6;z.batch=20e6
lead.enabled=true;lead.minimum=1e8;lead.batch=1e6
pending[z.name]=true;pending[lead.name]=true
tick(9000,false);poll()
tick(9015,false);poll()
assert(z.released and z.minimum==671e6 and lead.minimum==1e8 and sent==0,'released locks blocked growth')
cpus={{busy=true,cpu={}},free};tick(9029,false);poll()
cpus={free,free};tick(9030,false);poll()
assert(pending[z.name] and sent==0)
cpus={{busy=true,cpu={finalOutput=function()return {name=lead.name} end}},free}
tick(9060,false);poll()
assert(not pending[z.name] and z.enabled and pending[lead.name] and sent==0,'untracked lock did not clear')
tick(9075,false);poll()
assert(z.minimum==681e6 and lead.minimum==1e8 and sent==0)
z.enabled=false
cpus={free,free};tick(9080,false);poll();tick(9110,false);poll()
assert(sent==1 and lead.handle and lead.enabled and lead.minimum==1e8)
tick(9200,false);poll();assert(sent==1 and lead.handle and pending[lead.name])
]=])
files['/home/plasma_manager.cfg']=''
run([=[
init()
local zinc,lead=rules[10],rules[17]
snapshot={busy={},free=21,unknown=0,finals={}}
running=true;grow=true;increment=10;ceiling=1000
zinc.enabled=true;zinc.minimum=100;zinc.stock=200
lead.enabled=true;lead.minimum=100;lead.stock=200
raiseTargets(0)
assert(zinc.minimum==110 and lead.minimum==100)
zinc.enabled=false;raiseTargets(60);assert(lead.minimum==100)
pending[zinc.name]=true
reconcile(zinc,0)
snapshot.busy={{names={}}};reconcile(zinc,31)
assert(pending[zinc.name] and not zinc.clearSince)
snapshot.busy={};reconcile(zinc,40);reconcile(zinc,69);assert(pending[zinc.name])
reconcile(zinc,70);assert(not pending[zinc.name] and not zinc.enabled)
]=])
print('PASS zinc unlock, CPU uncertainty, expansion fixed targets and automatic refill')
files['/home/plasma_manager.cfg']=''
run([=[
init()
local r=rules[32]
assert(r.name=='molten.curium' and r.label=='熔融锔' and not r.index and not r.enabled)
local sent=0
me.getCpus=function()return {{busy=false}} end
me.getFluidsInNetwork=function()return {
  {name='molten.curium',size=239472,isCraftable=true},
  {name='plasma.curium',size=999999,isCraftable=true}} end
me.getCraftable=function(filter,kind)return {request=function(n)
  assert(filter.name==r.name and kind=='fluid' and n==10000)
  sent=sent+1;return {hasFailed=function()return false end,isComputing=function()return true end}
end} end
tick(9300,false);poll()
assert(r.stock==239472 and r.craft and not byName['plasma.curium'])
width,height,page=160,50,2;screen(width,height);draw()
input('touch',122,26);assert(selected==r)
r.enabled=true;r.minimum=250000;r.batch=10000
running=true;grow=true;poll();poll()
assert(sent==1 and pending[r.name] and r.minimum==250000)
]=])
print('PASS molten curium stock, page 2 selection and single fluid order')
local installer=assert(io.open('install.lua')):read('*a')
local cfg=files['/home/plasma_manager.cfg']
local boot='/home/.shrc'
files[boot]='echo hello\n'
files['/home/plasma_manager.lua']='old'
local env=setmetatable({io=disk,loadfile=function(p)
  assert(files[p]:gsub('\r',''):match('^(.-)%s*$')==src:gsub('\r',''):match('^(.-)%s*$'))
  return function()end
end},{__index=_G})
local install=assert(load(installer,'install','t',env))
install();install()
assert(files[boot]=='echo hello\n\n/home/plasma_manager.lua\n')
assert(files['/home/plasma_manager.lua.previous']=='old')
assert(files['/home/plasma_manager.cfg']==cfg)
print('PASS installer, update, boot, backup, config')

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
  {name='exciteddtcc',size=0,isCraftable=true}}
local me={address='abc',getStoredPower=function()return 100 end,
  getFluidsInNetwork=function()assert(not down); return fluids end,
  getFluidInNetwork=function()return nil end,
  getCraftable=function(filter,kind)
    assert(kind=='fluid')
    if filter.name=='plasma.boron' then return nil end
    return {request=function(n)
      local h={name=filter.name,n=n}
      assert(files['/home/plasma_manager.cfg']:find('#pending='..h.name,1,true))
      h.hasFailed=function()return h.failed,'request failed (missing resources?)' end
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
assert(online and #rules==17 and rules[16].stock==3e12)
assert(rules[1].priority==8 and rules[1].batch==1000)
assert(rules[3].craft and rules[3].stock==0 and not rules[7].craft)
assert(parseAmount('1.5K')==1500 and parseAmount('2m')==2e6 and parseAmount('3G')==3e9 and parseAmount('1T')==1e12)
assert(trim('氦铁A',3)=='氦')
for _,wh in ipairs({{72,25},{80,25},{106,33},{160,50}}) do
  width,height=wh[1],wh[2]
  for i=1,3 do page=i;screen(width,height);draw() end
  page=1;edit={key='batch',text='1T'};screen(width,height);draw();edit=nil
end
local labels=screen(width,height);draw()
input('touch',42,5);assert(selected==rules[5])
input('touch',2,height-4);assert(edit.key=='minimum')
edit.text='2M';accept();assert(selected.minimum==2e6)
for i=2,3 do local r=rules[i];r.enabled=true;r.minimum=10000;r.batch=500 end
rules[3].priority=9;running=true;poll();poll()
assert(#orders==2 and orders[1].name=='plasma.calcium' and orders[2].n==1000)
orders[1].failed=true;orders[2].done=true
tick(5,true);poll();assert(not online and count()==2)
fluids[1].size=2000;tick(10,false);poll();assert(online and #orders==3 and orders[3].name=='plasma.iron')
assert(rules[3].issue=='失败' and rules[1].issue=='完成')
manual=rules[3];poll()
assert(notice:find('冷却中') and notice:find('30'),notice)
assert(rules[3].detail:find('未接单'))
assert(failureReason('request failed (missing resources)'):find('资源'))
me.getCpus=function() return {{busy=true},{busy=false}} end
assert(cpuInfo(me):find('1/2'))
fluids[1].size=0;orders[3].cancel=true;tick(15,false);poll();assert(#orders==4 and rules[2].issue=='取消')
]=])
run([=[
init();poll();assert(pending['plasma.helium'] and not rules[1].handle)
assert(rules[5].minimum==2e6 and rules[3].priority==9)
local n=#orders;poll();assert(#orders==n)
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

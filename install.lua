-- 自包含安装器。可从软盘运行，或通过网络下载。
local fs=require('filesystem')
local path='/home/plasma_manager.lua'
local source=[====[
-- GTNH 2.9.2 / OpenComputers + OpenOS
local component = require('component')
local computer = require('computer')
local event = require('event')
local filesystem = require('filesystem')
local keyboard = require('keyboard')
local term = require('term')
local unicode = require('unicode')

local CONFIG = '/home/plasma_manager.cfg'
local MAX_AMOUNT = 9007199254740991
local POLL = 5
local RETRY = 30
local gpu = component.gpu
local keys = keyboard.keys
local colors = {
  background = 0x000000, panel = 0x191C20, selected = 0x233951,
  text = 0xE0EAF2, muted = 0x8DA5BC, accent = 0x79C9FF,
  green = 0x85DC9A, amber = 0xFFD07B, red = 0xFF9999,
}
local rules, byName, buttons = {}, {}, {}
local width, height = 0, 0
local page, selected, roundRobin = 1, nil, 0
local running, quitting, changed = false, false, true
local edit, confirm, online, manual, dirty, saveFailed
local limit, nextPoll = 2, 0
local pending, priorities = {}, {}
local notice = '点下限和下单量进行配置'
local lockedAddress, chosenAddress

for _, arg in ipairs({...}) do
  if arg == '--help' then
    print('plasma_manager.lua [--me=<OC组件地址>]')
    print('触屏：改下限、下单量和开关。设置保存在 ' .. CONFIG)
    return
  end
  local address = arg:match('^%-%-me=(.+)$')
  if address then
    lockedAddress = address
  else
    error('未知参数 ' .. arg)
  end
end

local function listME()
  local candidates = {}
  for _, kind in ipairs({'me_interface', 'me_controller'}) do
    for address in component.list(kind, true) do
      candidates[#candidates + 1] = {address = address, kind = kind}
    end
  end
  table.sort(candidates, function(a, b) return a.address < b.address end)
  return candidates
end

local function findME()
  local address = lockedAddress or chosenAddress
  if address then
    local ok, kind = pcall(component.type, address)
    if ok and (kind == 'me_interface' or kind == 'me_controller') then
      local connected, proxy = pcall(component.proxy, address)
      if connected and proxy then return proxy end
    end
    return nil, '指定的网络组件不在线'
  end
  local candidates = listME()
  if #candidates > 1 then return nil, '有多个网络组件，请指定地址或只接一个适配器' end
  if #candidates == 1 then return component.proxy(candidates[1].address) end
  return nil, '未找到网络接口或控制器，请检查电脑适配器'
end

local function validId(name)
  return #name <= 120 and name:match('^[%w_.: %-]+$') ~= nil
end

local function addRule(name, label, minimum, batch, enabled)
  local existing = byName[name]
  if existing then
    if label and label ~= name then existing.label = label end
    return existing, false
  end
  local rule = {
    name = name, label = label or name, minimum = minimum or 0,
    batch = batch or 0, enabled = enabled or false, retryAt = 0, priority = 1,
  }
  rules[#rules + 1], byName[name] = rule, rule
  return rule, true
end

local allCPUs=true
local grow,increment,ceiling,nextRaise=false,10000000,1000000000,0
local function loadConfig()
  local path = CONFIG
  if not filesystem.exists(path) and filesystem.exists(path .. '.bak') then path = path .. '.bak' end
  local file, err = io.open(path, 'r')
  if not file then
    if filesystem.exists(path) then error('无法读取配置 ' .. tostring(err)) end
    return
  end
  for line in file:lines() do
    local n, p = line:match('^#priority=([%w_.: %-]+)=(%d+)$')
    if n then priorities[n] = tonumber(p) end
    local id = line:match('^#pending=([%w_.: %-]+)$')
    if id then pending[id] = true end
    limit = math.min(64, math.max(1, tonumber(line:match('^#limit=(%d+)$')) or limit))
    if line=='#auto=1' then notice='已升级并行保护，自动暂停，请核对旧单' end
    if line=='#guardAuto=1' then notice='升级后已暂停，请核对旧单' end
    if line=='#run8=1' then notice='升级已暂停，核对旧单后可启动' end
    if line=='#run10=1' then running=true end
    if line=='#grow=1' then grow=true end
    increment=tonumber(line:match('^#step=(%d+)$')) or increment
    ceiling=tonumber(line:match('^#cap=(%d+)$')) or ceiling
    if line=='#scope=plasma' then allCPUs=false end
    local address = line:match('^#me=([%w-]+)$')
    if address then chosenAddress = address end
    local name, min, batch, enabled, label = line:match('^([^\t]+)\t(%d+)\t(%d+)\t([01])\t(.*)$')
    if name and not name:match('^exciteddt') and validId(name) and tonumber(min) <= MAX_AMOUNT and tonumber(batch) <= MAX_AMOUNT then
      addRule(name, label ~= '' and label or name, tonumber(min), tonumber(batch), enabled == '1')
    end
  end
  file:close()
end

local function saveConfig()
  local temporary, backup = CONFIG .. '.tmp', CONFIG .. '.bak'
  local file, err = io.open(temporary, 'w')
  if not file then return nil, err end
  local ok = true
  if chosenAddress then ok, err = file:write('#me=' .. chosenAddress .. '\n') end
  if ok then ok, err = file:write('#limit='..limit..'\n#run10='..(running and 1 or 0)..'\n#scope='..(allCPUs and 'all' or 'plasma')..'\n') end
  if ok then ok,err=file:write(string.format('#grow=%d\n#step=%.0f\n#cap=%.0f\n',grow and 1 or 0,increment,ceiling)) end
  if ok then
    for _, rule in ipairs(rules) do
      if not rule.rank or rule.enabled or rule.minimum~=0 or rule.batch~=0 or rule.priority~=1 or pending[rule.name] then
        local label = rule.label:gsub('[\t\r\n]', ' ')
        ok, err = file:write(string.format('%s\t%.0f\t%.0f\t%d\t%s\n',
          rule.name, rule.minimum, rule.batch, rule.enabled and 1 or 0, label))
        if ok then ok,err = file:write('#priority='..rule.name..'='..rule.priority..'\n') end
        if ok and pending[rule.name] then ok,err = file:write('#pending='..rule.name..'\n') end
        if not ok then break end
      end
    end
  end
  if ok then ok, err = file:flush() end
  local closeOk, _, closeErr = pcall(file.close, file)
  if not ok then return nil, err end
  if not closeOk or closeErr then return nil, closeErr or '无法关闭配置文件' end
  local moved = false
  if filesystem.exists(CONFIG) then
    if filesystem.exists(backup) then
      ok, err = filesystem.remove(backup)
      if not ok then return nil, err end
    end
    ok, err = filesystem.rename(CONFIG, backup)
    if not ok then return nil, err end
    moved = true
  end
  ok, err = filesystem.rename(temporary, CONFIG)
  if not ok and moved then filesystem.rename(backup, CONFIG) end
  return ok, err
end

local function writeConfig()
  local safe, ok = pcall(saveConfig)
  saveFailed = not (safe and ok)
  if not saveFailed then dirty = false; return true end
  running = false
  notice = '保存失败，已暂停，请检查硬盘'
  return false
end

local function formatAmount(value)
  if value == nil then return '—' end
  for _, unit in ipairs({{1e12,'T'}, {1e9,'G'}, {1e6,'M'}, {1e3,'K'}}) do
    if value >= unit[1] then
      local number = string.format('%.3f', value / unit[1]):gsub('0+$', ''):gsub('%.$', '')
      return number .. unit[2]
    end
  end
  return string.format('%.0f', value)
end

local function parseAmount(input)
  input = input:upper():gsub('[,%s_]', ''):gsub('L$', '')
  local number, suffix = input:match('^(%d*%.?%d+)([KMGT]?)$')
  local factors = {[''] = 1, K = 1e3, M = 1e6, G = 1e9, T = 1e12}
  local value = number and tonumber(number) * factors[suffix]
  if value and value <= MAX_AMOUNT then
    local integral = math.floor(value)
    local rounded = value - integral >= 0.5 and integral + 1 or integral
    if math.abs(rounded - value) < 0.000001 then return rounded end
  end
  return nil
end
local groups = {'一档基础','二档新增','三档新增','四档新增'}
-- 2.9.2 存档流体注册表，去除空和无效占位。扩展项不设置 index，避免扩大批量取消范围。
local catalog=[[
entangled_quarkgluonplasma=纠缠夸克胶子等离子体
plasma.advancednitinol=高级镍钛诺等离子体
plasma.aluminium=铝等离子体
plasma.antimony=锑等离子体
plasma.ardite=阿迪特等离子体
plasma.argon=氩等离子体
plasma.arsenic=砷等离子体
plasma.astraltitanium=星体钛等离子体
plasma.barium=钡等离子体
plasma.bedrockium=基岩等离子体
plasma.beryllium=铍等离子体
plasma.bromine=溴等离子体
plasma.cadmium=镉等离子体
plasma.caesium=铯等离子体
plasma.californium=锎等离子体
plasma.carbon=碳等离子体
plasma.celestialtungsten=天体钨等离子体
plasma.cerium=铈等离子体
plasma.chlorine=氯等离子体
plasma.chromaticglass=彩色玻璃等离子体
plasma.chrome=铬等离子体
plasma.cobalt=钴等离子体
plasma.copper=铜等离子体
plasma.cosmicneutronium=宇宙中子态素等离子体
plasma.creon=创律合金等离子体
plasma.curium=锔等离子体
plasma.desh=戴斯等离子体
plasma.deuterium=氘等离子体
plasma.draconium=龙等离子体
plasma.draconiumawakened=觉醒龙等离子体
plasma.dragonblood=龙血等离子体
plasma.dysprosium=镝等离子体
plasma.erbium=铒等离子体
plasma.europium=铕等离子体
plasma.fermium=镄等离子体
plasma.flerovium_gt5u=第114号元素等离子体
plasma.fluorine=氟等离子体
plasma.force=力量等离子体
plasma.francium_gt5u=钫等离子体
plasma.gadolinium=钆等离子体
plasma.gallium=镓等离子体
plasma.germanium=锗等离子体
plasma.gold=金等离子体
plasma.hafnium=铪等离子体
plasma.helium_3=氦-3等离子体
plasma.holmium=钬等离子体
plasma.hydrogen=氢等离子体
plasma.hypogen=海珀珍等离子体
plasma.ichorium=灵宝等离子体
plasma.indium=铟等离子体
plasma.infinity=无尽等离子体
plasma.iodine=碘等离子体
plasma.iridium=铱等离子体
plasma.krypton=氪等离子体
plasma.lanthanum=镧等离子体
plasma.lead=铅等离子体
plasma.lithium=锂等离子体
plasma.lutetium=镥等离子体
plasma.magic=魔力等离子体
plasma.magnesium=镁等离子体
plasma.manganese=锰等离子体
plasma.mercury=汞等离子体
plasma.meteoriciron=陨铁等离子体
plasma.molybdenum=钼等离子体
plasma.naquadah=硅岩等离子体
plasma.naquadria=超能硅岩等离子体
plasma.neodymium=钕等离子体
plasma.neon=氖等离子体
plasma.neptunium=镎等离子体
plasma.neutronium=中子等离子体
plasma.oriharukon=奥利哈钢等离子体
plasma.osmium=锇等离子体
plasma.palladium=钯等离子体
plasma.phosphorus=磷等离子体
plasma.platinum=铂等离子体
plasma.plutonium=钚-239等离子体
plasma.plutonium238=钚-238等离子体
plasma.plutonium241=钚-241等离子体
plasma.polonium=钋等离子体
plasma.potassium=钾等离子体
plasma.praseodymium=镨等离子体
plasma.promethium=钷等离子体
plasma.protactinium=镤等离子体
plasma.radium=镭等离子体
plasma.redstone=红石等离子体
plasma.rhenium=铼等离子体
plasma.rhodium=铑等离子体
plasma.rhugnor=鲁格诺等离子体
plasma.rubidium=铷等离子体
plasma.runite=虚恩等离子体
plasma.ruthenium=钌等离子体
plasma.samarium=钐等离子体
plasma.scandium=钪等离子体
plasma.selenium=硒等离子体
plasma.silicon=生硅等离子体
plasma.sixphasedcopper=六相铜等离子体
plasma.sodium=钠等离子体
plasma.strontium=锶等离子体
plasma.tantalum=钽等离子体
plasma.technetium=锝等离子体
plasma.tellurium=碲等离子体
plasma.terbium=铽等离子体
plasma.thallium=铊等离子体
plasma.thorium=钍等离子体
plasma.thorium232=钍-232等离子体
plasma.thulium=铥等离子体
plasma.tritanium=三钛等离子体
plasma.tritium=氚等离子体
plasma.tungsten=钨等离子体
plasma.uranium=铀-238等离子体
plasma.uranium232=铀-232等离子体
plasma.uranium233=铀-233等离子体
plasma.uranium235=铀-235等离子体
plasma.vanadium=钒等离子体
plasma.xenon=氙等离子体
plasma.ytterbium=镱等离子体
plasma.yttrium=钇等离子体
plasma.zirconium=锆等离子体
quarkgluonplasma=简并夸克胶子等离子体
redplasma=红色等离子体
silane-nitrogen plasma mixture=硅烷-氮等离子混合物
]]
local function extraLabel(id,label)
  if label=='' or label=='其他流体' or label:find('[a-zA-Z]') then
    return '扩展 '..id:gsub('^plasma%.','')
  end
  return label
end

local function init()
  loadConfig()
  local ids = {'helium','iron','calcium','niobium','radon','nickel','boron','sulfur',
    'nitrogen','zinc','silver','titanium','americium','bismuth','oxygen','tin'}
  local labels = {'氦','铁','钙','铌','氡','镍','硼','硫','氮','锌','银','钛','镅','铋','氧','锡'}
  for i,id in ipairs(ids) do
    local r = addRule('plasma.'..id, labels[i])
    r.index = i
  end
  local rank=16
  for id,label in catalog:gmatch('([^=\n]+)=([^\n]+)') do
    rank=rank+1
    local r=addRule(id,label)
    r.rank=rank
  end
  table.sort(rules,function(a,b)
    local x,y=a.index or a.rank or math.huge,b.index or b.rank or math.huge
    if x~=y then return x<y end
    return a.name < b.name
  end)
  for _,r in ipairs(rules) do
    r.restored=pending[r.name]
    r.priority = priorities[r.name] or 1
    if not r.index and not r.rank then r.label=extraLabel(r.name,r.label) end
  end
  selected = rules[1]
end

-- 每台处理器占一个名额。同一流体只能抵扣一份已确认的本机订单。
local snapshot
local function occupancy()
  local n,unseen=0,0
  local matched={}
  if snapshot then
    for _,task in ipairs(snapshot.busy) do
      if allCPUs or task.plasma then
        n=n+1
        for id in pairs(task.names) do
          local r=byName[id]
          if pending[id] and r and not matched[id] and (task.final==id or (r.handle and r.issue=='合成中')) then
            matched[id]=true
            break
          end
        end
      end
    end
  end
  for id in pairs(pending) do
    if not matched[id] and not (byName[id] and byName[id].released) then unseen=unseen+1 end
  end
  return n+unseen,unseen
end

local function count()
  local used=occupancy()
  return used
end

local function blocked()
  if not snapshot then return '处理器状态未知，停止下单' end
  local used,held=occupancy()
  if snapshot.unknown>0 then return '有 '..snapshot.unknown..' 台处理器待核对，稍后重查' end
  if used>=limit then return '名额已满：在制 '..(used-held)..'，预留 '..held end
  if snapshot.free<=held then return '无可用处理器，等待空位' end
end

local processors=''
local function readJobs(me)
  local jobs,free,total={},0,0
  local busy,task={}
  local function record(stack)
    if type(stack)~='table' or type(stack.name)~='string' or stack.name=='' then return false end
    jobs[stack.name]=true
    task.names[stack.name]=true
    if byName[stack.name] or stack.name:lower():find('plasma',1,true) then task.plasma=true end
    return true
  end
  local unknown,finals=0,{}
  local function identify(cpu)
    local ok,out=pcall(function() return cpu.finalOutput() end)
    if ok and record(out) then
      task.final=out.name
      finals[out.name]=true
      return true
    end
    local seen=false
    for _,item in pairs(cpu.activeItems()) do assert(record(item));seen=true end
    for _,item in pairs(cpu.pendingItems()) do assert(record(item));seen=true end
    return seen
  end
  for _,entry in pairs(me.getCpus()) do
    total=total+1
    if entry.busy==false then free=free+1
    else
      task={names={}}
      local ok,seen=pcall(identify,entry.cpu)
      if ok and seen then
        busy[#busy+1]=task
      else
        local valid,active=pcall(function() return entry.cpu.isBusy() end)
        if valid and active==false then free=free+1 else unknown=unknown+1 end
      end
    end
  end
  assert(total>0)
  return '空闲处理器 '..free..'/'..total,jobs,{busy=busy,free=free,unknown=unknown,finals=finals}
end

local function cpuInfo(me)
  local ok,msg,jobs,info=pcall(readJobs,me)
  if not ok then return '无法核对处理器，暂停下单',nil end
  return msg,jobs,info
end

local function failureReason(reason)
  local s=tostring(reason or ''):lower()
  if s:find('missing resources?',1,true) then return '网络未接单，请检查处理器容量和材料' end
  if s:find('missing resources',1,true) then return '合成计算取消，接口报告资源不足' end
  if s:find('no controller',1,true) then return '网络控制器不可用' end
  if s:find('no link',1,true) then return '合成任务连接丢失' end
  if s:find('exception',1,true) then return '合成计算异常，请检查样板和材料' end
  return '网络未返回明确原因'
end

local function cooldown(r)
  return math.max(0,math.ceil(r.retryAt-computer.uptime()))
end

-- 缩单只影响下一次请求，不写入用户的下限和批量。
local function resetRetry(r)
  r.attempt,r.retryAmount=0,nil
end

local function planRetry(r,reason,now)
  local why=tostring(reason or ''):lower()
  if not r.autoRequest or not running or not r.enabled or r.baseBatch~=r.batch
      or not (why=='request failed (missing resources?)' or why=='request failed (missing resources)') then
    resetRetry(r)
    return
  end
  local step=(r.attempt or 0)+1
  local n=step==1 and r.batch or math.floor(r.sentAmount/2)
  if step>4 or n<1 then resetRetry(r); return end
  r.attempt,r.retryAmount,r.retryAt=step,n,now+2
end

local function pollDelay()
  local delay=(snapshot and snapshot.unknown>0) and 2 or POLL
  if online and running then
    for _,r in ipairs(rules) do
      if r.retryAmount and r.enabled and not r.handle then
        local wait=r.retryAt-computer.uptime()
        if wait>0 then delay=math.min(delay,wait) end
      end
    end
  end
  return delay
end

local function observe(r, now)
  if not r.handle then return end
  local h=r.handle
  local ok,state,reason=pcall(function()
    local failed,why=h.hasFailed()
    if failed and tostring(why):lower():find('no link',1,true) then return '待核对' end
    if failed then return '失败',why end
    if h.isComputing() then return '计算中' end
    if h.isCanceled() then return '取消' end
    local done,info=h.isDone()
    if done and info then return '待核对' end
    if done then return '完成' end
    return '合成中'
  end)
  if not ok then r.issue='状态异常'; return end
  r.issue=state
  if state=='待核对' then
    r.handle=nil
    notice=r.label..'任务连接丢失，请核对后解锁'
    return
  end
  if state=='完成' or state=='失败' or state=='取消' then
    pending[r.name],r.handle,dirty=nil,nil,true
    r.retryAt=now+(state=='完成' and 0 or RETRY)
    if state~='失败' then resetRetry(r) end
    if state=='失败' then
      planRetry(r,reason,now)
      r.detail=failureReason(reason)
      local log=io.open('/home/plasma_failure.log','w')
      if log then
        log:write(r.name..' '..tostring(reason or ''):sub(1,1000))
        log:close()
      end
    elseif state=='取消' then r.detail='任务已取消'
    else
      r.detail=nil
      r.waitSince=now
      pending[r.name]=true
    end
    notice=r.label..'订单'..state..(r.detail and '  '..r.detail or '')
  end
end

local function scan()
  local me,why=findME()
  assert(me,why)
  assert(me.getStoredPower() > 0,'电力不足')
  local fluids=assert(me.getFluidsInNetwork())
  assert(type(fluids)=='table')
  local stocks={}
  for _,f in pairs(fluids) do
    assert(type(f.name)=='string')
    local id,label=f.name,tostring(f.label or '')
    if validId(id) and not id:match('^exciteddt') and (byName[id] or id:lower():find('plasma',1,true)
        or label:find('等离子',1,true) or label:lower():find('plasma',1,true)) then
      if not byName[id] then
        addRule(id, extraLabel(id,label))
        dirty=true
      end
      local amount=tonumber(f.size or f.amount)
      assert(amount and amount>=0 and stocks[id]==nil)
      stocks[id]={amount=amount,craft=f.isCraftable}
    end
  end
  -- 扩展目录中缺行且未配置的流体仅在选中时补查，避免逐轮查询百余种。
  for _,r in ipairs(rules) do
    local f=stocks[r.name]
    r.stock=f and f.amount or 0
    r.craft=f and f.craft==true
    if r.name:match('^exciteddt') then r.craft=false; r.enabled=false
    elseif (f and f.craft==nil) or (not f and
      (not r.rank or r.enabled or r==selected or pending[r.name] or r.minimum>0 or r.batch>0)) then
      local ok,recipe=pcall(me.getCraftable,{name=r.name},'fluid')
      r.craft=ok and not not recipe
      if r.craft and not f then
        local exact=me.getFluidInNetwork(r.name)
        if exact then r.stock=assert(tonumber(exact.size or exact.amount)) end
      end
    end
  end
  if not lockedAddress and not chosenAddress then chosenAddress=me.address; dirty=true end
  return me
end

local function submit(me,r,automatic)
  local ok,recipe=pcall(me.getCraftable,{name=r.name},'fluid')
  if not ok or not recipe then
    r.craft=false; notice='未找到流体样板'; return
  end
  r.released,r.absentAt,r.trackedStock,r.restored,r.clearSince=nil,nil,nil,nil,nil
  pending[r.name]=true
  if not writeConfig() then pending[r.name]=nil; return end
  if not automatic then resetRetry(r) end
  local amount=r.retryAmount or r.batch
  r.before=r.stock
  r.autoRequest,r.baseBatch,r.sentAmount=automatic,r.batch,amount
  r.retryAmount=nil
  local sent,h=pcall(function() return recipe.request(amount) end)
  if not sent or not h then
    notice='提交结果不明，请核对合成处理器'
    return
  end
  r.handle,r.issue=h,'已提交'
  notice=(automatic and '自动' or '手动')..r.label..'下单 '..formatAmount(amount)..' 升  库存 '..formatAmount(r.stock)..' / '..formatAmount(r.minimum)
end

-- 只有所有启用项已达标且没有未决任务时，才提高下一轮目标。
local function raiseTargets(now)
  if not grow or not running or edit or confirm or now<nextRaise or next(pending)
      or increment<=0 or ceiling<=0 or not snapshot then return end
  local changes={}
  for _,r in ipairs(rules) do
    if r.enabled then
      if not r.stock or r.minimum<=0 or r.stock<r.minimum or r.external then return end
      if r.minimum<ceiling then changes[r]=r.minimum end
    end
  end
  if not next(changes) then return end
  for r,old in pairs(changes) do r.minimum=math.min(ceiling,old+increment) end
  if not writeConfig() then
    for r,old in pairs(changes) do r.minimum=old end
    return
  end
  nextRaise=now+60
  notice='全部达标，已提高库存下限，本轮增加至多 '..formatAmount(increment)..' 升'
end

-- 取消只看最终输出。中间产物和待生产清单都不能证明订单目标。
local function previewCancel()
  running=false
  manual=nil
  if not writeConfig() then return end
  local ok,list=pcall(function() return assert(findME()).getCpus() end)
  if not ok or type(list)~='table' then notice='自动已暂停，读取处理器失败';return end
  local targets,unknown={},0
  for _,entry in pairs(list) do
    if entry.busy then
      local valid,out=pcall(function() return entry.cpu.finalOutput() end)
      if not valid or type(out)~='table' or not out.name then unknown=unknown+1
      elseif byName[out.name] and byName[out.name].index then
        targets[#targets+1]={cpu=entry.cpu,id=out.name}
      end
    end
  end
  if #targets==0 then
    notice='已暂停，可确认的目标订单为零，无法识别 '..unknown..' 单'
    return
  end
  confirm={targets=targets,unknown=unknown}
end

local function cancelTargets(plan)
  local n=0
  for _,t in ipairs(plan.targets) do
    local ok,done=pcall(function()
      if not t.cpu.isBusy() then return false end
      local output=t.cpu.finalOutput()
      if not output or output.name~=t.id then return false end
      return t.cpu.cancel()
    end)
    if ok and done then n=n+1 end
  end
  notice='已发取消请求 '..n..' 单，跳过 '..(#plan.targets-n+plan.unknown)..' 单，自动已暂停'
  nextPoll=0
end
-- 丢失句柄时，流体锁和并行名额分开处理。不可读的扫描不算作离线证据。
local function reconcile(r,now)
  if not pending[r.name] or r.handle or r.waitSince then return end
  if not snapshot or snapshot.unknown>0 then r.absentAt=nil;r.clearSince=nil;return end
  if r.external then
    r.absentAt,r.released,r.clearSince=nil,nil,nil
    if snapshot.finals[r.name] then r.trackedStock=r.trackedStock or r.before or r.stock end
    return
  end
  r.absentAt=r.absentAt or now
  local exact=true
  for _,task in ipairs(snapshot.busy) do
    if not task.final then exact=false;break end
  end
  if exact then r.clearSince=r.clearSince or now else r.clearSince=nil end
  if (r.restored or r.trackedStock) and r.clearSince and now-r.clearSince>=30 then
    pending[r.name],r.released,r.restored,r.clearSince=nil,nil,nil,nil
    r.issue,r.detail,dirty=nil,nil,true
    notice=r.label..'连续核对无在制，已解除旧锁'
    return
  end
  local elapsed=now-r.absentAt
  if elapsed<5 then return end
  if r.trackedStock and (r.stock>r.trackedStock or r.minimum>0 and r.stock>=r.minimum) then
    pending[r.name],r.trackedStock,r.absentAt,r.released=nil,nil,nil,nil
    r.issue,r.detail,dirty='完成',nil,true
    notice=r.label..'已回流，名额已释放'
  elseif elapsed>=15 then
    r.released=true
    r.detail='未见在制，仅锁此项，不占并行'
  end
end
local function poll()
  changed=true
  local once=manual
  manual=nil
  local ok,me=pcall(scan)
  if not ok then
    online=false
    for _,r in ipairs(rules) do r.stock=nil; r.craft=false;r.absentAt=nil;r.clearSince=nil;r.external=nil end
    notice=type(me)=='string' and me:match('([^:]+)$') or ''
    if not notice:find('网络') then notice='读取失败，请检查供电、频道和适配器' end
    return
  end
  if online==false then notice='网络已恢复' end
  online=true
  local now=computer.uptime()
  local finished=false
  for _,r in ipairs(rules) do
    if r.handle then
      observe(r,now)
      if r.issue=='完成' then finished=true end
    end
  end
  -- 完成事件可能晚于本轮第一次读取，按完成后的库存重新排序。
  if finished then
    ok,me=pcall(scan)
    if not ok then
      online=false
      for _,r in ipairs(rules) do r.stock=nil; r.craft=false end
      notice='订单完成后库存刷新失败，等待重新联网'
      writeConfig()
      return
    end
  end
  local jobs
  local stale=not snapshot or snapshot.unknown>0
  processors,jobs,snapshot=cpuInfo(me)
  if stale and snapshot and snapshot.unknown==0 then notice='处理器已核对' end
  local queue={}
  for i,r in ipairs(rules) do
    r.external=jobs and jobs[r.name]
    reconcile(r,now)
    if r.waitSince then
      if jobs and snapshot.unknown==0 and not r.external and (r.stock>r.before or r.stock>=r.minimum and r.minimum>0) then
        r.waitSince,pending[r.name],dirty=nil,nil,true
      elseif now-r.waitSince>=60 then
        r.waitSince=nil
        notice=r.label..'未确认库存回流，请核对后解锁'
      end
    end
    if r.stock>=r.minimum or not r.enabled or not running then resetRetry(r) end
    if jobs and not r.external and r.craft and not pending[r.name] and r.batch>0 and now>=r.retryAt then
      if r.issue~='完成' or now>r.retryAt then r.issue=nil end
      if (once and once==r) or (not once and running and r.enabled and r.stock<r.minimum) then
        r.position=i
        r.distance=(i-roundRobin-1)%#rules
        queue[#queue+1]=r
      end
    end
  end
  if jobs and snapshot.unknown==0 and not once then raiseTargets(now) end
  if (dirty or saveFailed) and not writeConfig() then return end
  if edit or confirm then return end
  if not jobs then notice=processors;return end
  if not queue[1] and notice:find('名额已满',1,true) and not blocked() then notice='已有空位，等待补货' end
  if snapshot.unknown>0 then notice=blocked();return end
  table.sort(queue,function(a,b)
    if a.stock~=b.stock then return a.stock<b.stock end
    if a.priority~=b.priority then return a.priority>b.priority end
    return a.distance<b.distance
  end)
  if once then
    if once.external then notice='处理器已有同种任务，未重复下单'
    elseif pending[once.name] then notice='已有任务，请勿重复提交'
    elseif not once.craft then notice='未检测到该流体的样板'
    elseif once.batch<=0 then notice='请设置单次下单量'
    elseif cooldown(once)>0 then notice=once.label..'冷却中，还需 '..cooldown(once)..' 秒'
    elseif blocked() then notice=blocked() end
  end
  local r=queue[1]
  if not r or saveFailed then return end
  local stop=blocked()
  if stop then notice=stop; return end
  roundRobin=r.position
  submit(me,r,once==nil)
end

local function trim(value, space)
  local out, used = {}, 0
  for i = 1, unicode.len(value) do
    local char = unicode.sub(value, i, i)
    used = used + unicode.wlen(char)
    if used > space then break end
    out[#out + 1] = char
  end
  return table.concat(out)
end

local function put(x, y, value, foreground, background, space)
  gpu.setForeground(foreground or colors.text)
  gpu.setBackground(background or colors.background)
  gpu.set(x, y, trim(tostring(value), space or width - x + 1))
end

local function bar(y, color)
  gpu.setBackground(color)
  gpu.fill(1, y, width, 1, ' ')
end

local function hit(x, y, span, action)
  buttons[#buttons + 1] = {x = x, y = y, span = span, action = action}
end

local function button(x, y, label, action, color)
  local caption = '[' .. label .. ']'
  put(x, y, caption, color or colors.accent, colors.panel)
  hit(x, y, unicode.wlen(caption), action)
end

local function status(r)
  if r.external and pending[r.name] then return '在制',colors.green end
  if r.released and pending[r.name] then return '仅锁本项',colors.amber end
  if r.waitSince then return '等回流',colors.amber end
  if r.external and not pending[r.name] then return '已有单',colors.amber end
  if pending[r.name] then return r.handle and r.issue or '待核对',colors.amber end
  if not online then return '离线',colors.red end
  if r.issue then return r.issue,colors.amber end
  if not r.craft then return '无样板',colors.muted end
  if not r.enabled then return '已停用',colors.muted end
  if r.stock>=r.minimum then return '充足',colors.green end
  return running and '待补充' or '暂停',colors.red
end

local function change(r,k,v)
  if k=='batch' or k=='enabled' then resetRetry(r) end
  r[k]=v
  if r.minimum==0 or r.batch==0 then r.enabled=false end
  if writeConfig() then notice='参数已保存' end
end

local titles={increment='每轮增加',ceiling='目标封顶',allMin='全体下限',allBatch='全体每单',minimum='库存下限',batch='单次下单量',priority='优先级',limit='最大并行数'}
local function accept()
  local n=parseAmount(edit.text)
  local k=edit.key
  if not n or (k=='priority' and n>999) or (k=='limit' and (n<1 or n>64)) then
    notice='输入无效，优先级范围 0 到 999，并行范围 1 到 64'
    return
  end
  edit=nil
  if k=='increment' or k=='ceiling' then
    if k=='increment' then increment=n else ceiling=n end
    if n==0 then grow=false end
    if writeConfig() then notice='已保存升限参数' end
    return
  end
  if k=='allMin' or k=='allBatch' then
    confirm={field=k=='allMin' and 'minimum' or 'batch',value=n,title=titles[k]}
    return
  end
  if k=='limit' then limit=n; writeConfig();nextPoll=0 else change(selected,k,n) end
end

local filtered=false
local function draw()
  changed=false
  buttons={}
  local c=colors
  gpu.setBackground(0)
  gpu.fill(1,1,width,height,' ')
  local cols=math.min(4,math.floor(width/35))
  local span=math.floor(width/cols)
  local view={}
  for i,r in ipairs(rules) do
    r.positionId=i
    if not filtered or i<=16 or (r.stock or 0)>0 or r.craft or r.enabled or pending[r.name] then
      view[#view+1]=r
    end
  end
  local pages=math.ceil(4/cols)+math.ceil((#view-16)/(cols*4))
  page=math.max(1,math.min(page,pages))
  local start=page<=math.ceil(4/cols) and (page-1)*cols or 4+(page-math.ceil(4/cols)-1)*cols
  local step=math.min(7,math.floor((height-10)/4))
  local lines=math.max(3,step-1)
  bar(1,c.panel)
  put(2,1,'超维度燃料  /  等离子体',c.accent,c.panel)
  put(28,1,online and '网络在线' or '网络断开',online and c.green or c.red,c.panel)
  local used,held=occupancy()
  local known=online and snapshot
  put(39,1,'并行 '..(known and (used-held) or '?')..'/'..limit,used>=limit and c.amber or c.text,c.panel,width-60)
  button(2,3,allCPUs and '全网计数' or '等离子计数',function()
    if running then notice='请先暂停自动，再切换计数范围';return end
    allCPUs=not allCPUs
    if writeConfig() then notice=allCPUs and '计入全网所有合成任务' or '只计入识别到的等离子体任务和本机预留' end
    nextPoll=0
  end,c.accent)
  if known then
    put(16,3,'在制 '..(used-held)..'  本机预留 '..held..'  空闲处理器 '..snapshot.free..(snapshot.unknown>0 and '  未知 '..snapshot.unknown or ''),c.muted,0,width-16)
  else put(16,3,'处理器状态未知，禁止下单',c.amber) end
  button(width-20,1,'刷新',function() nextPoll=0 end,c.amber)
  button(width-11,1,'退出',function() running=false; writeConfig(); quitting=true end)
  put(2,2,saveFailed and '保存失败，已暂停，请检查硬盘' or notice,c.amber,0,width-35)
  button(width-32,2,filtered and '显示全部' or '筛选扩展',function()
    filtered=not filtered
    page=math.ceil(4/cols)+1
  end,c.accent)
  button(width-18,2,'上页',function() page=page-1 end)
  put(width-11,2,page..'/'..pages,c.text,0,5)
  button(width-5,2,'下页',function() page=page+1 end)
  for col=0,cols-1 do
    local g=start+col+1
    local x,w=col*span+2,span-2
    if not (start<4 and g>4) and view[4*g-3] then
      local hue=({0x78CCFF,0x58E3BD,0xFFCB70,0xD6A4FF})[g] or c.accent
      put(x,4,(groups[g] or (filtered and '库存与样板' or '扩展等离子体'))..(g<=4 and '   /   累计 '..(g*4)..' 种' or ''),hue)
      for j=1,4 do
        local i=(g-1)*4+j
        local r=view[i]
        if r then
          local y=5+(j-1)*step
          local bg=r==selected and c.selected or c.panel
          local state,fg=status(r)
          local ratio=r.stock and r.minimum>0 and math.min(1,r.stock/r.minimum) or 0
          local ink=ratio>=1 and 0x2AD888 or ratio>=0.5 and 0xF7BB48 or 0xF55D76
          gpu.setBackground(bg)
          gpu.fill(x,y,w,lines,' ')
          put(x,y,string.format('%02d ',r.positionId)..r.label..(i<=16 and '等离子体' or ''),r==selected and hue or c.text,bg,w-10)
          put(x+w-unicode.wlen(state),y,state,fg,bg)
          put(x,y+1,formatAmount(r.stock)..' / '..formatAmount(r.minimum),c.text,bg,w)
          if step>=5 then put(x,y+2,'每单 '..formatAmount(r.batch)..'  优先 '..r.priority,c.muted,bg,w) end
          if step>=6 then put(x,y+3,(r.enabled and '自动开启' or '自动关闭')..(r.craft and not r.external and not pending[r.name] and '  ·  有样板' or ''),c.muted,bg,w) end
          gpu.setBackground(0x373C43)
          gpu.fill(x,y+lines-1,w,1,' ')
          local len=math.floor(w*ratio)
          if len>0 then gpu.setBackground(ink); gpu.fill(x,y+lines-1,len,1,' ') end
          for line=y,y+lines-1 do hit(x,line,w,function() selected=r; nextPoll=0 end) end
        end
      end
    end
  end
  local r=selected
  local y=height-5
  for line=y,height do bar(line,c.panel) end
  put(2,y,string.format('%02d  ',r.positionId or 0)..r.label..'   库存 '..(r.stock and string.format('%.0f',r.stock) or '未知')..' 升    '..(r.craft and '有流体样板' or '未检出样板'),c.accent,c.panel,width-2)
  local function row(line)
    local x=2
    return function(label,fn,color)
      button(x,line,label,fn,color)
      x=x+unicode.wlen(label)+3
    end
  end
  if edit then
    put(2,y+1,titles[edit.key]..'  '..edit.text..'_',c.amber,c.panel)
    if edit.key=='allMin' or edit.key=='allBatch' then
      put(2,y+2,'仅修改前16种，单位升。设为零会停用这16项。',c.muted,c.panel)
    end
    local add=row(y+3)
    for v in ('0123456789.KMGT'):gmatch('.') do
      add(v,function() if #edit.text<22 then edit.text=edit.text..v end end)
    end
    add=row(y+4)
    add('退格',function() edit.text=edit.text:sub(1,-2) end)
    add('清空',function() edit.text='' end)
    add('保存',accept,c.green)
    add('取消',function() edit=nil end)
  elseif confirm then
    if type(confirm)=='table' and confirm.targets then
      put(2,y+1,'取消前16种的 '..#confirm.targets..' 个订单？包括其他玩家提交的同类订单。',c.red,c.panel)
      put(2,y+2,'无法确认最终产物的 '..confirm.unknown..' 单会跳过。自动已暂停。',c.amber,c.panel)
    elseif type(confirm)=='table' then
      put(2,y+1,'确认将前16种的'..confirm.title..'改为 '..string.format('%.0f',confirm.value)..' 升？',c.amber,c.panel)
      put(2,y+2,'将覆盖该参数的单独设置，已提交的订单不变。',c.muted,c.panel)
    else
      put(2,y+1,confirm=='unlock' and '已在合成处理器确认旧单结束？解锁后该项将停用。' or '立即提交一单 '..formatAmount(r.batch)..' 升？',c.amber,c.panel)
    end
    local add=row(y+3)
    add('确认',function()
      if type(confirm)=='table' and confirm.targets then cancelTargets(confirm)
      elseif type(confirm)=='table' then
        for i=1,16 do
          local item=rules[i]
          if confirm.field=='batch' or confirm.value==0 then resetRetry(item) end
          item[confirm.field]=confirm.value
          if confirm.value==0 then item.enabled=false end
        end
        if writeConfig() then notice='已保存前16种的'..confirm.title end
        nextPoll=0
      elseif confirm=='unlock' then
        if r.external or not snapshot or snapshot.unknown>0 or not online then notice='仍有任务或未核实，不能解锁'
        else pending[r.name]=nil; change(r,'enabled',false) end
      else manual=r; nextPoll=0 end
      confirm=nil
    end,c.green)
    add('取消',function() confirm=nil end)
  else
    local add=row(y+1)
    for _,k in ipairs({'minimum','batch','priority'}) do
      add(titles[k]..' '..formatAmount(r[k]),function() edit={key=k,text=''} end)
    end
    add=row(y+2)
    add(r.enabled and '停用此项' or '启用此项',function()
      if r.minimum==0 or r.batch==0 then notice='请先设置下限和单次下单量'
      else change(r,'enabled',not r.enabled) end
    end,c.amber)
    if pending[r.name] and not r.handle and not r.waitSince and not r.external then
      add('核对解锁',function() confirm='unlock' end,c.red)
    else
      add('立即下单',function()
        if not online or not r.craft or pending[r.name] or r.batch==0 then notice='请检查联网、样板、单次下单量和已有任务'
        else confirm='order' end
      end,c.green)
    end
    add(running and '暂停自动' or '启动自动',function() running=not running; writeConfig(); nextPoll=0 end,running and c.red or c.green)
    add('最大并行 '..limit,function() edit={key='limit',text=''} end)
    add=row(y+3)
    add('全体下限',function() edit={key='allMin',text=''} end,c.amber)
    add('全体每单',function() edit={key='allBatch',text=''} end,c.amber)
    for _,n in ipairs({1000,1e6,1e9,1e12}) do
      add('下限+'..formatAmount(n),function() change(r,'minimum',math.min(MAX_AMOUNT,r.minimum+n)) end)
    end
    local wait=cooldown(r)
    local message=(wait>0 and '冷却中 '..wait..' 秒  ' or '')..(online and processors or '网络离线')
    if r.handle and r.sentAmount then message=message..'  本单 '..formatAmount(r.sentAmount)..' 升'
    elseif r.retryAmount then message=message..'  待重试 '..formatAmount(r.retryAmount)..' 升' end
    put(2,y+4,message..(r.detail and '  上次：'..r.detail or ''),r.detail and c.amber or c.muted,c.panel,width-2)
    add=row(y+5)
    add(grow and '升限开' or '升限关',function()
      if increment<=0 or ceiling<=0 then notice='先设置每轮增量和封顶值';return end
      grow=not grow
      if writeConfig() then notice=grow and '全部启用项达标后自动提高目标' or '自动升限已关闭' end
    end,grow and c.green or c.amber)
    add('增量 '..formatAmount(increment),function() edit={key='increment',text=''} end)
    add('封顶 '..formatAmount(ceiling),function() edit={key='ceiling',text=''} end)
    add('取消等离子单',previewCancel,c.red)
  end
end

local function input(kind,a,b)
  if kind=='touch' then
    for _,v in ipairs(buttons) do
      if v.y==b and a>=v.x and a<v.x+v.span and (not (edit or confirm) or b>=height-5) then
        v.action(); changed=true; return
      end
    end
  elseif kind=='key_down' and edit then
    if b==keys.enter then accept()
    elseif b==keys.back then edit.text=edit.text:sub(1,-2)
    elseif b==keys.escape then edit=nil
    elseif a>0 and a<128 and string.char(a):match('[%d%.kKmMgGtTlL]') and #edit.text<22 then
      edit.text=edit.text..string.char(a):upper()
    end
    changed=true
  end
end

local oldWidth,oldHeight=gpu.getResolution()
local oldForeground,oldBackground=gpu.getForeground(),gpu.getBackground()
width,height=gpu.maxResolution()
assert(width>=72 and height>=25,'需要至少 72 × 25 的显示区域')
local buffer
local ok,err=xpcall(function()
  gpu.setResolution(width,height)
  term.setCursorBlink(false)
  if gpu.allocateBuffer and gpu.bitblt then
    local allocated,id=pcall(gpu.allocateBuffer,width,height)
    if allocated and id and id>0 then buffer=id end
  end
  init()
  while not quitting do
    if computer.uptime()>=nextPoll then
      poll()
      nextPoll=computer.uptime()+pollDelay()
    end
    if selected and selected.retryAt>computer.uptime() and not edit and not confirm then
      local left=cooldown(selected)
      if selected.displayWait~=left then selected.displayWait=left; changed=true end
    end
    if changed then
      if buffer then gpu.setActiveBuffer(buffer) end
      draw()
      if buffer then gpu.setActiveBuffer(0); gpu.bitblt(0,1,1,width,height,buffer,1,1) end
    end
    local kind,_,a,b=event.pull(0.5)
    if kind=='interrupted' then break end
    input(kind,a,b)
  end
end,debug.traceback)
if buffer then gpu.setActiveBuffer(0); gpu.freeBuffer(buffer) end
gpu.setResolution(oldWidth,oldHeight)
gpu.setForeground(oldForeground)
gpu.setBackground(oldBackground)
term.clear()
if not ok then error(err,0) end
]====]
assert(load(source,'='..path),'程序不完整')
local function read(p)
  if not fs.exists(p) then return '' end
  local f=assert(io.open(p,'r'))
  local s=f:read('*a')
  f:close()
  return s or ''
end
local function replace(p,s)
  local tmp,old=p..'.new',p..'.previous'
  local f=assert(io.open(tmp,'w'))
  assert(f:write(s))
  assert(f:flush())
  f:close()
  assert(read(tmp)==s,'写入校验失败，请检查磁盘')
  local exists=fs.exists(p)
  if exists then
    if fs.exists(old) then assert(fs.remove(old)) end
    assert(fs.rename(p,old))
  end
  local ok,err=fs.rename(tmp,p)
  if not ok and exists then fs.rename(old,p) end
  assert(ok,err)
end
if read(path)~=source then replace(path,source) end
local boot='/home/.shrc'
local before=read(boot)
if not before:find('plasma_manager',1,true) then
  replace(boot,before..'\n'..path..'\n')
end
print('安装完成，原配置保留。启动管理器。')
assert(loadfile(path))()


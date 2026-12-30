local settle_ms = 400
local opening_ms = 3000
local fresh_ms = 10000
local most_tries = 12
local pin_key = "tamamo.output"
local say = {
  stopped = "%s が抜けたので、音を止めています",
  moved = "%s が抜けたので、音を %s に移しました",
  back = "音を %s に戻しました",
  absent = "固定した機器が無いので、音を止めています",
}
local state = State ("tamamo-app-output")
local pins = state:load ()
local apps, sinks, held, closing = {}, {}, {}, {}
local serials, wants, titles, came, mine = {}, {}, {}, {}, {}
local adopt
local default, waiting

nodes = ObjectManager { Interest { type = "node" } }
ports = ObjectManager { Interest { type = "port" } }
links = ObjectManager { Interest { type = "link" } }
metas = ObjectManager { Interest { type = "metadata", Constraint { "metadata.name", "=", "default" } } }

local function current ()
  local m = metas:lookup ()
  local v = m and m:find (0, "default.audio.sink")
  return v and Json.Raw (v):parse ().name
end

local function channels (id, dir)
  local t = {}
  for p in ports:iterate { Constraint { "node.id", "=", id }, Constraint { "port.direction", "=", dir } } do
    local q = p.properties
    if q ["port.monitor"] ~= "true" and (q ["format.dsp"] or ""):find ("audio") then table.insert (t, q) end
  end
  table.sort (t, function (x, y) return tonumber (x ["port.id"]) < tonumber (y ["port.id"]) end)
  return t
end

local function position (list, id)
  for i, p in ipairs (list) do if p ["object.id"] == id then return i end end
end

local function present (name)
  for id, n in pairs (sinks) do if n == name then return id end end
end

local function linkedTo (id, name)
  for _, h in pairs (held) do if h.app == id and h.name == name then return h end end
end

local function remember (id, app)
  local shape = {}
  for _, h in pairs (held) do
    if h.app == id and h.name == app.at then
      local i = position (channels (id, "out"), h.port)
      if i and h.into then table.insert (shape, { i, h.into }) end
    end
  end
  if #shape > 0 then app.shape = shape end
end

local function fitted (app, out, into)
  local t = {}
  for _, w in ipairs (app.shape or {}) do
    local n = #into == 1 and 1 or w [2]
    if out [w [1]] and into [n] then table.insert (t, { w [1], n }) end
  end
  if #t == 0 then
    for i = 1, #into == 1 and #out or math.min (#out, #into) do t [i] = { i, #into == 1 and 1 or i } end
  end
  return t
end

local function route (id, app, name, alone)
  local to = name and present (name)
  local out, into = channels (id, "out"), to and channels (to, "in") or {}
  if to and (#into == 0 or #out == 0) then return false end
  local have = {}
  for l in links:iterate () do
    local p = l.properties
    local at = p ["link.output.node"] == id and sinks [p ["link.input.node"]]
    if at and p ["link.input.node"] == to then
      have [p ["link.output.port"] .. ">" .. p ["link.input.port"]] = true
    elseif at and (alone or at == app.at) then
      closing [l ["bound-id"]] = true
      l:request_destroy ()
    end
  end
  if not to then return true end
  for _, w in ipairs (fitted (app, out, into)) do
    local a, b = out [w [1]] ["object.id"], into [w [2]] ["object.id"]
    if not have [a .. ">" .. b] then
      mine [a .. ">" .. b] = true
      local l = Link ("link-factory", {
        ["link.output.node"] = id, ["link.output.port"] = a,
        ["link.input.node"] = to, ["link.input.port"] = b,
        ["object.linger"] = true })
      l:activate (Feature.Proxy.BOUND, function () end)
      app.links = app.links or {}
      table.insert (app.links, l)
    end
  end
  app.at = name
  return true
end

local function tell (app, text)
  notifications = notifications or Plugin.find ("notifications-api")
  if notifications then notifications:call ("send", app.name, text) end
end

local function fresh (name)
  return came [name] and GLib.get_monotonic_time () - came [name] < fresh_ms * 1000
end

local function real (name)
  return name and name ~= "auto_null" and present (name)
end

local function report (app, pin, was, done)
  local gone = was and was ~= "auto_null" and not present (was) and was
  if pin and not present (pin) then
    if gone and not app.lost then
      tell (app, say.stopped:format (titles [gone]))
    elseif app.enforce and not app.lost then
      tell (app, say.absent)
    end
    app.lost = pin
  elseif done and real (app.at) and was ~= app.at then
    if gone or (app.lost and app.lost ~= app.at and fresh (app.at)) then
      tell (app, say.moved:format (titles [gone or app.lost], titles [app.at]))
      app.lost = gone or app.lost
    elseif app.lost == app.at and fresh (app.at) then
      tell (app, say.back:format (titles [app.at]))
      app.lost = nil
    end
  elseif gone and not app.goal and not app.lost then
    tell (app, say.stopped:format (titles [gone]))
    app.lost = gone
  end
end

local function goalOf (app, pin, now)
  if pin then return (app.enforce or app.cut) and pin or app.goal end
  if app.enforce then return now end
  if app.home and present (app.home) then return app.home end
  if app.at and app.at == default and now and now ~= default then return now end
  if app.at and not present (app.at) then
    if app.at ~= default and app.at ~= "auto_null" then app.home = app.at end
    return now
  end
  if app.cut and app.at then return app.at end
  return app.goal
end

local function settle ()
  local now, again = current (), false
  for l in links:iterate () do if not held [l ["bound-id"]] then adopt (l) end end
  for id, app in pairs (apps) do
    local pin, was = pins [app.name], app.at
    local goal, done = goalOf (app, pin, now), false
    if goal then
      done = route (id, app, goal, pin ~= nil)
      app.tries = done and 0 or (app.tries or 0) + 1
      app.goal = not done and app.tries < most_tries and goal or nil
      if done and goal == app.home then app.home = nil end
      if app.goal then again = true end
    end
    report (app, pin, was, done)
    if pin and not present (pin) and app.at == pin then app.at = nil end
    if not app.goal then app.enforce, app.cut = nil, nil end
  end
  if now then default = now end
  return again
end

local soon
soon = function ()
  if waiting then waiting:destroy () end
  waiting = Core.timeout_add (settle_ms, function () waiting = nil; if settle () then soon () end; return false end)
end

adopt = function (l)
  local p = l.properties
  local id, sink = p ["link.output.node"], p ["link.input.node"]
  local app = apps [id]
  if not app or not sinks [sink] then return end
  local name, wire = sinks [sink], p ["link.output.port"] .. ">" .. p ["link.input.port"]
  held [l ["bound-id"]] = { app = id, sink = sink, name = name, came = came [name], port = p ["link.output.port"], into = position (channels (sink, "in"), p ["link.input.port"]) }
  if mine [wire] then
    mine [wire] = nil
    return
  end
  app.home, app.goal = nil, nil
  if not app.at or name == default or not linkedTo (id, app.at) then app.at = name end
  if name == app.at then remember (id, app) end
  local pin = pins [app.name]
  if pin and name ~= pin and GLib.get_monotonic_time () - app.born < opening_ms * 1000 then
    app.enforce = true
    soon ()
  end
end

links:connect ("object-added", function (_, l) adopt (l) end)

links:connect ("object-removed", function (_, l)
  local key = l ["bound-id"]
  local h, ours = held [key], closing [key]
  held [key], closing [key] = nil, nil
  local app = h and apps [h.app]
  if not app or ours then return end
  Core.timeout_add (settle_ms // 2, function ()
    if not sinks [h.sink] or came [h.name] ~= h.came or app.at ~= h.name then return false end
    if linkedTo (h.app, app.at) then
      remember (h.app, app)
    else
      local other
      for _, o in pairs (held) do if o.app == h.app then other = o.name end end
      app.at, app.shape, app.home = other, nil, nil
      if other then remember (h.app, app) end
    end
    return false
  end)
end)

nodes:connect ("object-added", function (_, n)
  local p, id = n.properties, tostring (n ["bound-id"])
  if p ["media.class"] == "Audio/Sink" then
    sinks [id] = p ["node.name"]
    came [p ["node.name"]] = GLib.get_monotonic_time ()
    titles [p ["node.name"]] = p ["node.description"] or p ["node.name"]
    serials [p ["object.serial"]] = p ["node.name"]
    local m = metas:lookup ()
    for stream, name in pairs (wants) do
      if m and name == p ["node.name"] then m:set (stream, "target.object", "Spa:Id", p ["object.serial"]) end
    end
    for _, app in pairs (apps) do if pins [app.name] == p ["node.name"] then app.enforce = true end end
    soon ()
  elseif p ["client.api"] == "jack" then
    local pin = pins [p ["node.name"]]
    apps [id] = { name = p ["node.name"], born = GLib.get_monotonic_time (), enforce = pin and true or nil }
    local m = metas:lookup ()
    if pin and m then m:set (n ["bound-id"], pin_key, "Spa:String", pin) end
    if pin then soon () end
  end
end)

nodes:connect ("object-removed", function (_, n)
  local id = tostring (n ["bound-id"])
  if sinks [id] then
    for app_id, app in pairs (apps) do if app.at == sinks [id] then app.cut = true end end
    sinks [id] = nil
    soon ()
  end
  apps [id] = nil
  wants [n ["bound-id"]] = nil
end)

metas:connect ("object-added", function (_, m)
  default = current ()
  m:connect ("changed", function (_, subject, key, _, value)
    if key == "default.audio.sink" then soon () return end
    if key == "target.object" then
      if not value or value == "-1" then
        wants [subject] = nil
      elseif serials [value] then
        wants [subject] = serials [value]
      end
      return
    end
    local app = key == pin_key and apps [tostring (subject)]
    if not app then return end
    if value == "" then value = nil end
    if pins [app.name] == value then return end
    pins [app.name] = value
    state:save_after_timeout (pins)
    app.enforce, app.home = true, nil
    soon ()
  end)
end)

metas:activate ()
nodes:activate ()
ports:activate ()
links:activate ()

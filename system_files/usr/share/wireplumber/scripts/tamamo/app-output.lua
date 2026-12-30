local settle_ms = 400
local opening_ms = 3000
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
local serials, wants, titles, came = {}, {}, {}, {}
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

local function route (id, app, name)
  local to = name and present (name)
  local into = to and channels (to, "in") or {}
  if to and #into == 0 then return end
  local have = {}
  for l in links:iterate () do
    local p = l.properties
    if p ["link.output.node"] == id and sinks [p ["link.input.node"]] then
      if p ["link.input.node"] == to then
        have [p ["link.output.port"] .. ">" .. p ["link.input.port"]] = true
      else
        closing [l ["bound-id"]] = true
        l:request_destroy ()
      end
    end
  end
  if not to then return end
  local out = channels (id, "out")
  local plan = app.plan
  if not plan or #plan == 0 then
    plan = {}
    for i = 1, math.min (#out, #into) do plan [i] = { i, i } end
  end
  for _, w in ipairs (plan) do
    local a, b = out [w [1]], into [#into == 1 and 1 or w [2]]
    if a and b and not have [a ["object.id"] .. ">" .. b ["object.id"]] then
      have [a ["object.id"] .. ">" .. b ["object.id"]] = true
      local l = Link ("link-factory", {
        ["link.output.node"] = id, ["link.output.port"] = a ["object.id"],
        ["link.input.node"] = to, ["link.input.port"] = b ["object.id"],
        ["object.linger"] = true })
      l:activate (Feature.Proxy.BOUND, function () end)
      app.links = app.links or {}
      table.insert (app.links, l)
    end
  end
  app.at = name
end

local function tell (app, text)
  notifications = notifications or Plugin.find ("notifications-api")
  if notifications then notifications:call ("send", app.name, text) end
end

local function report (app, was, to)
  local title = to and titles [to]
  if was and was ~= "auto_null" and not present (was) then
    if to and to ~= "auto_null" and present (to) then
      tell (app, say.moved:format (titles [was], title))
    elseif not app.lost then
      tell (app, say.stopped:format (titles [was]))
    end
    app.lost = true
  elseif to and came [to] and app.lost then
    tell (app, say.back:format (title))
    app.lost = nil
  elseif to and not present (to) and app.enforce and not app.lost then
    tell (app, say.absent)
    app.lost = true
  end
end

local function settle ()
  local now = current ()
  for id, app in pairs (apps) do
    local pin, was = pins [app.name], app.at
    if pin then
      if app.enforce then route (id, app, pin) end
    elseif app.enforce then
      route (id, app, now)
    elseif app.home and present (app.home) then
      route (id, app, app.home)
      app.home = nil
    elseif app.at and app.at == default and now and now ~= default then
      route (id, app, now)
    elseif app.at and not present (app.at) and now then
      if app.at ~= default then app.home = app.at end
      route (id, app, now)
    end
    if pin then
      report (app, was == pin and was, pin)
      if not present (pin) and app.at == pin then app.at = nil end
    elseif was then
      report (app, was, app.at)
    end
    app.enforce = nil
  end
  came = {}
  if now then default = now end
end

local function soon ()
  if waiting then waiting:destroy () end
  waiting = Core.timeout_add (settle_ms, function () waiting = nil; settle (); return false end)
end

local function remember (id, app)
  local out, plan = channels (id, "out"), {}
  for _, h in pairs (held) do
    if h.app == id and h.name == app.at then
      local i = position (out, h.port)
      if i and h.into then table.insert (plan, { i, h.into }) end
    end
  end
  if #plan > 0 then app.plan = plan end
end

links:connect ("object-added", function (_, l)
  local p = l.properties
  local id, sink = p ["link.output.node"], p ["link.input.node"]
  local app = apps [id]
  if not app or not sinks [sink] then return end
  held [l ["bound-id"]] = { app = id, sink = sink, name = sinks [sink], port = p ["link.output.port"], into = position (channels (sink, "in"), p ["link.input.port"]) }
  app.at = sinks [sink]
  remember (id, app)
  local pin = pins [app.name]
  if pin and app.at ~= pin and GLib.get_monotonic_time () - app.born < opening_ms * 1000 then
    app.enforce = true
    soon ()
  end
end)

links:connect ("object-removed", function (_, l)
  local key = l ["bound-id"]
  local h, ours = held [key], closing [key]
  held [key], closing [key] = nil, nil
  local app = h and apps [h.app]
  if not app or ours then return end
  Core.timeout_add (settle_ms // 2, function ()
    if not sinks [h.sink] then return false end
    local left = false
    for _, o in pairs (held) do if o.app == h.app then left = true end end
    if left then remember (h.app, app) elseif app.at == h.name then app.at, app.plan, app.home = nil, nil, nil end
    return false
  end)
end)

nodes:connect ("object-added", function (_, n)
  local p, id = n.properties, tostring (n ["bound-id"])
  if p ["media.class"] == "Audio/Sink" then
    sinks [id] = p ["node.name"]
    came [p ["node.name"]] = true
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
  if sinks [id] then sinks [id] = nil; soon () end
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

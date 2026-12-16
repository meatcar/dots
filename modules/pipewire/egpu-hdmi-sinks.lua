-- Creates eGPU HDMI sinks for displays chosen by ELD monitor name, and
-- recreates them when the route ELD changes.
-- NOTE: ACP names a node after the ELD only if the ELD is valid at creation.
-- On eGPU hotplug it is not, and monitor.alsa.rules never re-run.
local card_name = "HDA ATI HDMI"
local sinks = {
  ["LG TV SSCR2"] = { name = "egpu-tv", description = "eGPU LG TV" },
}

cutils = require ("common-utils")
log = Log.open_topic ("s-egpu-hdmi-sinks")

-- device bound-id -> node key -> Node
local created = {}

local function route_info (route)
  local info = {}
  local struct = route.info or {}
  for i = 2, #struct, 2 do
    info [struct [i]] = struct [i + 1]
  end
  return info
end

local function wanted_sinks (device)
  local wanted = {}
  for p in device:iterate_params ("EnumRoute") do
    local route = cutils.parseParam (p, "EnumRoute")
    if route and route.direction == "Output" and route.available == "yes" then
      local info = route_info (route)
      local sink = sinks [info ["device.product.name"]]
      local pcm = (info ["port.availability-group"] or ""):match ("pcm=(%d+)")
      if sink and pcm then
        local path = "hw:" .. device.properties ["api.alsa.card"] .. "," .. pcm
        wanted [sink.name .. " " .. path] = {
          ["factory.name"] = "api.alsa.pcm.sink",
          ["media.class"] = "Audio/Sink",
          ["node.name"] = sink.name,
          ["node.description"] = sink.description,
          ["node.pause-on-idle"] = false,
          ["api.alsa.path"] = path,
          ["audio.channels"] = info ["audio.channels.detected"],
        }
      end
    end
  end
  return wanted
end

local function sync (device_id, wanted)
  local nodes = created [device_id] or {}
  for key, node in pairs (nodes) do
    if not wanted [key] then
      log:notice ("Removing " .. key)
      node:request_destroy ()
      nodes [key] = nil
    end
  end
  for key, props in pairs (wanted) do
    if not nodes [key] then
      log:notice ("Creating " .. key)
      local node = Node ("adapter", props)
      node:activate (Feature.Proxy.BOUND, function (_, err)
        if err then
          log:warning ("Failed to create " .. key .. ": " .. tostring (err))
        end
      end)
      nodes [key] = node
    end
  end
  created [device_id] = next (nodes) and nodes or nil
end

SimpleEventHook {
  name = "device/egpu-hdmi-sinks",
  interests = {
    EventInterest {
      Constraint { "event.type", "=", "device-added" },
    },
    EventInterest {
      Constraint { "event.type", "=", "device-params-changed" },
      Constraint { "event.subject.param-id", "=", "EnumRoute" },
    },
    EventInterest {
      Constraint { "event.type", "=", "device-removed" },
    },
  },
  execute = function (event)
    local device = event:get_subject ()
    if device.properties ["api.alsa.card.name"] ~= card_name then
      return
    end
    local removed = event:get_properties () ["event.type"] == "device-removed"
    sync (device ["bound-id"], removed and {} or wanted_sinks (device))
  end,
}:register ()

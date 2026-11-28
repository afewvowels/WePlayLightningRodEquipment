local ATTRACTOR = "lre-hidden-attractor"
local EQUIPMENT = "lre-lightning-rod-equipment"
local MOD_DATA = "lre-lightning-planets"
local UPDATE_INTERVAL = 6 -- ticks

local function init()
  storage.attractors = storage.attractors or {} -- [player_index] = LuaEntity
  storage.vehicles = storage.vehicles or {} -- [unit_number] = LuaEntity with a rod
  storage.vehicle_attractors = storage.vehicle_attractors or {} -- [unit_number] = LuaEntity
end

-- Unlock the equipment for every force that can craft the lightning rod. This
-- covers saves where the mod was added after the unlock technology was already
-- researched (the game does not unlock new recipes retroactively), and
-- start-planet mods that change the tech tree.
local function sync_recipe(force)
  if not (force and force.valid) then return end
  local rod = force.recipes["lightning-rod"]
  local ours = force.recipes["lre-lightning-rod-equipment"]
  if rod and ours and rod.enabled and not ours.enabled then
    ours.enabled = true
  end
end

local function sync_all_recipes()
  for _, force in pairs(game.forces) do sync_recipe(force) end
end

script.on_event(defines.events.on_research_finished, function(event)
  sync_recipe(event.research.force)
end)

script.on_event(defines.events.on_force_created, function(event)
  sync_recipe(event.force)
end)

-- Planets and moons that have lightning, built in data-final-fixes.lua from
-- every planet prototype's lightning_properties. Not saved: it is rebuilt
-- from the prototypes the first time it is needed after each load.
local lightning_planets
local function get_lightning_planets()
  if not lightning_planets then
    local entry = prototypes.mod_data[MOD_DATA]
    lightning_planets = (entry and entry.data) or { fulgora = true }
  end
  return lightning_planets
end

local function has_lightning(surface)
  local planet = surface and surface.planet
  if not planet then return false end
  return get_lightning_planets()[planet.name] == true
end

local function find_rods(grid)
  local rods = {}
  if not (grid and grid.valid) then return rods end
  for _, eq in pairs(grid.equipment) do
    if eq.name == EQUIPMENT then rods[#rods + 1] = eq end
  end
  return rods
end

-- Give one rod back to a player: their cursor if it is free or holds the same
-- item, otherwise their inventory, otherwise the ground.
local function give_to_player(player, quality)
  local stack = { name = EQUIPMENT, count = 1, quality = quality }
  local cursor = player.cursor_stack
  if cursor then
    if not cursor.valid_for_read then
      if cursor.set_stack(stack) then return end
    elseif cursor.name == EQUIPMENT and cursor.quality.name == quality
      and cursor.count < cursor.prototype.stack_size then
      cursor.count = cursor.count + 1
      return
    end
  end
  if player.insert(stack) > 0 then return end
  local entity = player.character or player
  player.surface.spill_item_stack{ position = entity.position, stack = stack }
end

-- Takes one rod out of a grid and hands the item back to the player.
-- Returns true if it was removed.
local function take_rod(grid, rod, player)
  local quality = rod.quality and rod.quality.name or "normal"
  grid.take{ equipment = rod }
  if rod.valid then return false end -- the grid refused; do not duplicate it
  give_to_player(player, quality)
  return true
end

local function warn(player)
  player.create_local_flying_text{ text = { "lre.one-per-grid" }, create_at_cursor = true }
  player.play_sound{ path = "utility/cannot_build" }
end

-- Only one rod per grid. This runs when a player places equipment...
script.on_event(defines.events.on_player_placed_equipment, function(event)
  local placed = event.equipment
  if not (placed and placed.valid and placed.name == EQUIPMENT) then return end
  local grid = event.grid
  local player = game.get_player(event.player_index)
  if not (player and grid and grid.valid) then return end
  if #find_rods(grid) > 1 and take_rod(grid, placed, player) then
    warn(player)
  end
end)

-- Move energy captured by an attractor into the batteries of the wearer's
-- equipment grid. Whatever does not fit stays in the attractor's buffer and
-- is retried on the next update.
local function transfer_energy(attractor, grid)
  local available = attractor.energy
  if available <= 0 then return end

  for _, eq in pairs(grid.equipment) do
    if available <= 0 then break end
    if eq.type == "battery-equipment" then
      local room = eq.max_energy - eq.energy
      if room > 0 then
        local moved = math.min(room, available)
        eq.energy = eq.energy + moved
        available = available - moved
      end
    end
  end

  attractor.energy = available
end

local VEHICLE_TYPES = {
  "car", "spider-vehicle", "locomotive", "cargo-wagon", "fluid-wagon", "artillery-wagon",
}

-- Vehicles whose grid holds a rod keep attracting lightning whether or not
-- anyone is inside them, like other passive equipment such as laser defense.
local function track_vehicle(entity)
  init()
  if entity and entity.valid and entity.unit_number and entity.grid
    and #find_rods(entity.grid) > 0 then
    storage.vehicles[entity.unit_number] = entity
  end
end

-- Finds vehicles that got a rod without an event we heard about (for example
-- delivered by construction robots, or saves from before vehicle support).
local function scan_vehicles()
  init()
  storage.vehicle_scan_done = true
  for _, surface in pairs(game.surfaces) do
    if has_lightning(surface) then
      for _, vehicle in pairs(surface.find_entities_filtered{ type = VEHICLE_TYPES }) do
        track_vehicle(vehicle)
      end
    end
  end
end

script.on_event(defines.events.on_equipment_inserted, function(event)
  local equipment = event.equipment
  if not (equipment and equipment.valid and equipment.name == EQUIPMENT) then return end
  local grid = event.grid
  local owner = grid and grid.valid and grid.entity_owner
  if owner and owner.valid and owner.type ~= "character" then track_vehicle(owner) end
end)

script.on_event(defines.events.on_player_driving_changed_state, function(event)
  local player = game.get_player(event.player_index)
  if player and player.vehicle then track_vehicle(player.vehicle) end
end)

local function remove_attractor(player_index)
  local ent = storage.attractors[player_index]
  if ent and ent.valid then ent.destroy() end
  storage.attractors[player_index] = nil
end

local function update_player(player)
  local index = player.index
  local character = player.character
  local ent = storage.attractors[index]

  -- A rod in the vehicle being ridden takes priority over one in the player's
  -- armor. The vehicle's own attractor handles it, so the player gets none.
  local vehicle = player.vehicle
  if vehicle and vehicle.valid and vehicle.grid
    and #find_rods(vehicle.grid) > 0 then
    if ent then remove_attractor(index) end
    return
  end

  local grid, rods = nil, {}
  if player.connected and character and character.valid
    and has_lightning(character.surface) then
    grid = character.grid
    rods = find_rods(grid)
  end

  if #rods == 0 then
    if ent then remove_attractor(index) end
    return
  end

  -- ...and this catches rods that got in some other way (scripts, other mods).
  if #rods > 1 then
    local removed = false
    for i = 2, #rods do
      if take_rod(grid, rods[i], player) then removed = true end
    end
    if removed then warn(player) end
  end

  if not (ent and ent.valid) or ent.surface ~= character.surface then
    if ent then remove_attractor(index) end
    ent = character.surface.create_entity{
      name = ATTRACTOR,
      position = character.position,
      force = character.force,
      raise_built = false,
    }
    storage.attractors[index] = ent
  elseif ent.valid then
    ent.teleport(character.position)
  end

  if ent and ent.valid then
    transfer_energy(ent, grid)
  end
end

local function remove_vehicle_attractor(unit_number)
  local ent = storage.vehicle_attractors[unit_number]
  if ent and ent.valid then ent.destroy() end
  storage.vehicle_attractors[unit_number] = nil
end

local function update_vehicles()
  init() -- also creates the tables in saves that never ran on_configuration_changed
  -- Saves that have never scanned for vehicles do it once, on the first update.
  if not storage.vehicle_scan_done then scan_vehicles() end
  for unit_number, vehicle in pairs(storage.vehicles) do
    local grid = vehicle.valid and vehicle.grid
    if not (grid and grid.valid and #find_rods(grid) > 0) then
      -- Destroyed, rod removed, or grid gone: stop tracking.
      remove_vehicle_attractor(unit_number)
      storage.vehicles[unit_number] = nil
    elseif not has_lightning(vehicle.surface) then
      remove_vehicle_attractor(unit_number)
    else
      local ent = storage.vehicle_attractors[unit_number]
      if not (ent and ent.valid) or ent.surface ~= vehicle.surface then
        if ent then remove_vehicle_attractor(unit_number) end
        ent = vehicle.surface.create_entity{
          name = ATTRACTOR,
          position = vehicle.position,
          force = vehicle.force,
          raise_built = false,
        }
        storage.vehicle_attractors[unit_number] = ent
      else
        ent.teleport(vehicle.position)
      end
      if ent and ent.valid then transfer_energy(ent, grid) end
    end
  end
  -- Attractors whose vehicle is no longer tracked.
  for unit_number in pairs(storage.vehicle_attractors) do
    if not storage.vehicles[unit_number] then remove_vehicle_attractor(unit_number) end
  end
end

script.on_nth_tick(3600, scan_vehicles)

script.on_nth_tick(UPDATE_INTERVAL, function()
  for _, player in pairs(game.connected_players) do
    update_player(player)
  end
  update_vehicles()
  -- Clean up attractors for players who disconnected or were removed.
  local stale = {}
  for index in pairs(storage.attractors) do
    local player = game.get_player(index)
    if not (player and player.valid and player.connected) then
      stale[#stale + 1] = index
    end
  end
  for _, index in pairs(stale) do remove_attractor(index) end
end)

script.on_init(function()
  init()
  sync_all_recipes()
  scan_vehicles()
end)

script.on_configuration_changed(function()
  init()
  sync_all_recipes()
  scan_vehicles()
end)

script.on_event(defines.events.on_player_died, function(event)
  remove_attractor(event.player_index)
end)

script.on_event(defines.events.on_player_left_game, function(event)
  remove_attractor(event.player_index)
end)

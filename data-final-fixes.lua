-- Unlock the equipment together with the lightning rod, whichever technology
-- (or start-planet mod) makes the rod available. If nothing can be found it
-- falls back to a list of Fulgora technologies, and finally to being
-- available from the start, so the mod never fails to load.
local OURS = "lre-lightning-rod-equipment"
local ROD = "lightning-rod"
local recipe = data.raw["recipe"][OURS]
local rod = data.raw["recipe"][ROD]
local unlocked = false

-- 1. The rod is already available from the start (some start-planet mods do this).
if rod and rod.enabled ~= false then
  recipe.enabled = true
  unlocked = true
end

-- 2. Every technology that unlocks the rod also unlocks the equipment.
for _, tech in pairs(data.raw["technology"]) do
  local unlocks_rod = false
  for _, effect in pairs(tech.effects or {}) do
    if effect.type == "unlock-recipe" and effect.recipe == ROD then
      unlocks_rod = true
      break
    end
  end
  if unlocks_rod then
    table.insert(tech.effects, { type = "unlock-recipe", recipe = OURS })
    unlocked = true
  end
end

-- 3. Fallback: the first of these technologies that exists.
if not unlocked then
  local candidates = { "planet-discovery-fulgora", "lightning-collector", "electromagnetic-science-pack" }
  for _, tech_name in ipairs(candidates) do
    local tech = data.raw["technology"][tech_name]
    if tech then
      tech.effects = tech.effects or {}
      table.insert(tech.effects, { type = "unlock-recipe", recipe = OURS })
      unlocked = true
      break
    end
  end
end

-- 4. Last resort.
if not unlocked then
  recipe.enabled = true
end

-- Record every planet or moon that has lightning, so control.lua can tell at
-- runtime whether a surface uses lightning. Planets from other mods are
-- included, because lightning is defined on each planet prototype.
local lightning_planets = {}
for name, planet in pairs(data.raw["planet"] or {}) do
  if planet.lightning_properties then
    lightning_planets[name] = true
  end
end

data:extend({
  {
    type = "mod-data",
    name = "lre-lightning-planets",
    data = lightning_planets,
  },
})

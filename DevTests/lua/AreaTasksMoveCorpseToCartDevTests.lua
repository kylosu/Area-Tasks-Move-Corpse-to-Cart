require "ZomboidDevTests"
local Wait, Kit = ZomboidDevTests.Wait, ZomboidDevTests.Kit

local FRAME_MS = 100

local function squareAt(dx, dy)
	local player = getPlayer()
	return getCell():getGridSquare(math.floor(player:getX()) + dx, math.floor(player:getY()) + dy, 0)
end

--- The middle of a road in Muldraugh.
local function onRoad() return Kit.teleport(10674, 9363, 0) end

--- A zombie to turn into a body once its clothes have loaded.
local function zombieAt(dx, dy, outfit)
	local square = squareAt(dx, dy)
	local zombie = addZombiesInOutfit(square:getX(), square:getY(), 0, 1, outfit, 0):get(0)
	zombie:dressInNamedOutfit(outfit)
	zombie:resetModelNextFrame()
	zombie:setUseless(true)
	return zombie
end

local function body(zombie)
	zombie:DoZombieInventory() -- without this the body has no clothes
	local corpse = IsoDeadBody.new(zombie, false)
	Kit.onCleanup(function()
		if corpse:getSquare() then corpse:getSquare():removeCorpse(corpse, false) end
	end)
	assert(corpse:isZombie(), "the body is not a zombie's")
	return corpse
end

local function parkCart(dx, dy)
	local square = squareAt(dx, dy)
	local cart = square:AddWorldInventoryItem("SaucedCarts.ShoppingCart", 0.5, 0.5, 0)
	Kit.onCleanup(function()
		local object = cart:getWorldItem()
		if object then square:transmitRemoveItemFromSquare(object) end
	end)
	return cart
end

local function loaded(cart)
	local items, count = cart:getItemContainer():getItems(), 0
	for i = 0, items:size() - 1 do
		if SaucedCarts.CorpseStorage.isCorpseItem(items:get(i)) then count = count + 1 end
	end
	return count
end

------------------------------------------------------------------ how many bodies fit

local function capacityBatch(id, multiplier, bodies, expected)
	ZomboidDevTests.batch {
		id = id,
		sandbox = { Zombies = 6, ["SaucedCarts.EnableCorpseStorage"] = true,
			["SaucedCarts.CapacityMultiplier"] = multiplier },
		cases = { {
			id = id .. ".fills-up", limit = 200,
			steps = {
				onRoad,
				function(c)
					c.state.cart = parkCart(-2, 1)
					for i = 0, bodies - 1 do body(zombieAt(1 + i % 3, -2 + math.floor(i / 3), "Postal")) end
					return Wait.seconds(2)
				end,
				function(c)
					local square = squareAt(-2, 1)
					local x, y = math.floor(getPlayer():getX()), math.floor(getPlayer():getY())
					AreaTasks.Tasks.MoveCorpsesToTrolley.onSelected(getPlayer(),
						AreaTasks.Core.makeBounds(x + 1, y - 2, x + 3, y, 0), square, c.state.cart)
					return Wait.untilTrue(function() return loaded(c.state.cart) > expected end, 25 * bodies)
				end,
				function(c)
					c:evidence("capacity", c.state.cart:getItemContainer():getCapacity())
					c:evidence("bodies loaded", loaded(c.state.cart))
					c:equal(expected, loaded(c.state.cart), "bodies in the cart")
				end,
			},
		} },
	}
end

capacityBatch("capacity", 100, 3, 2)
capacityBatch("capacity-double", 200, 6, 5)

------------------------------------------------------------------ the Workshop clip

local cursor = { x = 0, y = 0, isDown = false }
local scene = "start"

--- The game's own menus and Area Tasks ask these for the mouse, so the player's real mouse is left alone.
local function takeOverMouse()
	local realX, realY = getMouseX, getMouseY
	getMouseX = function() return cursor.x end
	getMouseY = function() return cursor.y end
	Kit.onCleanup(function() getMouseX, getMouseY = realX, realY end)
	Kit.replace(UIManager, "getLastPicked", function() return nil end)
	Kit.replace(ISContextMenu, "onMouseMoveOutside", function() end)
end

--- The harness runs the game in debug mode, which adds menu entries that players never see.
local function hideDebugMenus()
	local real = isDebugEnabled
	isDebugEnabled = function() return false end
	Kit.onCleanup(function() isDebugEnabled = real end)
	Events.OnFillWorldObjectContextMenu.Remove(DebugContextMenu.doDebugMenu)
	getDebugOptions():setBoolean("UI.HideDebugContextMenuOptions", true)
end

local function hideWindows()
	for _, window in ipairs({ getPlayerInventory(0), getPlayerLoot(0), getPlayerHotbar(0) }) do
		window:setVisible(false)
	end
	Kit.replace(getPlayerHotbar(0), "prerender", function() end)
	Kit.replace(getPlayerHotbar(0), "render", function() end)
end

local function clearWeather()
	getClimateManager():stopWeatherAndThunder()
	for _, id in ipairs({ ClimateManager.FLOAT_FOG_INTENSITY, ClimateManager.FLOAT_CLOUD_INTENSITY,
		ClimateManager.FLOAT_DESATURATION }) do
		local float = getClimateManager():getClimateFloat(id)
		float:setAdminValue(0)
		float:setEnableAdmin(true)
	end
end

--- Saves a picture every FRAME_MS and prints what tools/make-workshop-clips.py needs: the time, the scene and
--- the pointer, which screenshots leave out.
local function startFilming(c)
	local began, frame, nextAt = getTimestampMs(), 0, 0
	Kit.listen("OnTick", function()
		local elapsed = getTimestampMs() - began
		if elapsed < nextAt then return end
		print(string.format("[film] %04d %d %s %.0f %.0f %s %d", frame, elapsed, scene, cursor.x, cursor.y,
			cursor.isDown and "down" or "up", loaded(c.state.cart)))
		getCore():TakeFullScreenshot(string.format("clip-%04d.png", frame))
		frame = frame + 1
		nextAt = elapsed + FRAME_MS
	end)
end

--- Slides the pointer to a place on the screen. `target` is asked again each tick.
local function moveTo(target, ms)
	local fromX, fromY, began = cursor.x, cursor.y, getTimestampMs()
	return Wait.untilTrue(function()
		local part = math.min(1, (getTimestampMs() - began) / ms)
		local eased = part * part * (3 - 2 * part)
		local x, y = target()
		cursor.x, cursor.y = math.floor(fromX + (x - fromX) * eased), math.floor(fromY + (y - fromY) * eased)
		local menu = getPlayerContextMenu(0)
		while menu and menu:getIsVisible() do
			menu.mouseOut = false
			menu:onMouseMove(0, 0)
			menu = menu.subMenu
		end
		return part >= 1
	end, 20)
end

local function tile(dx, dy)
	local x, y = math.floor(getPlayer():getX()) + dx + 0.5, math.floor(getPlayer():getY()) + dy + 0.5
	return function() return isoToScreenX(0, x, y, 0), isoToScreenY(0, x, y, 0) end
end

--- The middle of a menu entry, and the menu it is in.
local function entry(path)
	local menu = getPlayerContextMenu(0)
	for depth, name in ipairs(path) do
		local index
		for i, option in ipairs(menu.options) do
			if option.name == name then index = i end
		end
		assert(index, "no menu entry called " .. name)
		if depth == #path then
			return function()
				return menu:getAbsoluteX() + 70, menu:getAbsoluteY() + menu.padTopBottom + (index - 0.5) * menu.itemHgt
			end, menu
		end
		menu = menu:getSubMenu(menu.options[index].subOption)
	end
end

--- Goes across into the entry's menu first and then down to the entry, as a player has to: the menu closes when
--- the pointer crosses another entry of the menu before it.
local function acrossTo(path, ms)
	local target = entry(path)
	return moveTo(function() return (target()), cursor.y end, ms)
end

local AREA, CORPSES, TROLLEY = "Area Tasks", "Move Corpses", "To Trolley"

ZomboidDevTests.batch {
	id = "page-clip",
	sandbox = { Zombies = 6, Helicopter = 1, MetaEvent = 1, Alarm = 1, ["SaucedCarts.EnableCorpseStorage"] = true },
	cases = { {
		id = "page-clip.load-two", limit = 240,
		steps = {
			onRoad,
			function(c)
				Kit.wearOutfit()
				for _ = 1, 8 do getCore():doZoomScroll(0, -1) end
				getCore():doZoomScroll(0, 1)
				clearWeather()
				getGameTime():setTimeOfDay(12)
				hideWindows()
				hideDebugMenus()
				takeOverMouse()
				getPlayer():setDir(IsoDirections.SE)
				c.state.cart = parkCart(-2, 1)
				c.state.zombies = { zombieAt(2, -2, "Postal"), zombieAt(2, 0, "ConstructionWorker") }
				cursor.x, cursor.y = getCore():getScreenWidth() / 2 - 60, getCore():getScreenHeight() / 2 + 170
				return Wait.seconds(5)
			end,
			function(c)
				for _, zombie in ipairs(c.state.zombies) do body(zombie) end
				return Wait.seconds(2)
			end,
			function(c)
				startFilming(c)
				return Wait.seconds(0.5)
			end,
			function()
				scene = "menu"
				return moveTo(function() return getCore():getScreenWidth() / 2 - 260, getCore():getScreenHeight() / 2 - 250 end, 600)
			end,
			function(c)
				local x, y = cursor.x, cursor.y
				local square = getCell():getGridSquare(math.floor(screenToIsoX(0, x, y, 0)), math.floor(screenToIsoY(0, x, y, 0)), 0)
				local objects = {}
				for i = 0, square:getObjects():size() - 1 do table.insert(objects, square:getObjects():get(i)) end
				ISWorldObjectContextMenu.createMenu(0, objects, x, y, false)
				local names = {}
				for _, option in ipairs(getPlayerContextMenu(0).options) do table.insert(names, option.name) end
				c:evidence("menu", table.concat(names, " | "))
				return Wait.seconds(0.5)
			end,
			function() return moveTo((entry({ AREA })), 500) end,
			function() return Wait.seconds(0.4) end,
			function() return acrossTo({ AREA, CORPSES }, 350) end,
			function() return moveTo((entry({ AREA, CORPSES })), 450) end,
			function() return Wait.seconds(0.4) end,
			function() return acrossTo({ AREA, CORPSES, TROLLEY }, 350) end,
			function() return moveTo((entry({ AREA, CORPSES, TROLLEY })), 350) end,
			function() return Wait.seconds(0.5) end,
			function()
				local _, menu = entry({ AREA, CORPSES, TROLLEY })
				cursor.isDown = true
				menu:onMouseUp(menu:getMouseX(), menu:getMouseY())
				return Wait.seconds(0.2)
			end,
			function(c)
				cursor.isDown = false
				scene = "area"
				c.state.ui = AreaTasks.Selection.activeByPlayer[0]
				c:check(c.state.ui ~= nil, "the menu starts the selection")
				return moveTo(tile(1, -3), 700)
			end,
			function(c)
				cursor.isDown = true
				c.state.ui:onMouseDownOutside(0, 0)
				return moveTo(tile(3, 1), 1000)
			end,
			function() return Wait.seconds(0.4) end,
			function(c)
				c.state.ui:onMouseUpOutside(0, 0)
				cursor.isDown = false
				scene = "cart"
				c:equal("destination", c.state.ui.phase, "the bodies are selected")
				return moveTo(tile(-2, 1), 900)
			end,
			function() return Wait.seconds(0.7) end,
			function(c)
				cursor.isDown = true
				c.state.ui:onMouseDownOutside(0, 0)
				c:check(c.state.ui.closed, "the click picks the cart")
				return Wait.seconds(0.3)
			end,
			function(c)
				cursor.isDown = false
				scene = "work"
				return Wait.untilTrue(function() return loaded(c.state.cart) == 2 end, 120)
			end,
			function(c)
				c:equal(2, loaded(c.state.cart), "bodies in the cart")
				scene = "done"
				return Wait.seconds(1.5)
			end,
		},
	} },
}

require "AreaTasks/API"

if AreaTasks.API_VERSION ~= 1 then
    print("[AreaTasksMoveCorpseToCart] Expected Area Tasks API version 1.")
    return
end

require "AreaTasks/Tasks/MoveCorpses"
require "SaucedCarts/TimedActions/ISCartLoadCorpseAction"

if AreaTasks.Tasks.MoveCorpsesToTrolley then return end

local corpses = AreaTasks.Tasks.MoveCorpses
local storage = SaucedCarts.CorpseStorage
local worker = AreaTasks.WorkController
local moved = "The selected trolley moved or is no longer available."
local lost = "You stopped dragging the corpse."
local failed = "Could not confirm the load. Check the trolley and the ground nearby."

local function available()
    if isClient() then return false, "To Trolley requires single-player." end
    if not storage.isEnabled() then
        return false, "Turn on Enable Corpse Storage in the SaucedCarts sandbox settings."
    end
    return true
end

local function canLoad(cart)
    local enabled, reason = available()
    if not enabled then return false, reason end
    local weight = 20
    if IsoGameCharacter and IsoGameCharacter.getWeightAsCorpse then
        local ok, value = pcall(IsoGameCharacter.getWeightAsCorpse)
        if ok and type(value) == "number" then weight = value end
    end
    local fits, why = storage.canLoadCorpseIntoCart(cart, weight)
    if fits then return true end
    if why == "cart full" then return false, "The trolley is full." end
    return false, "This trolley cannot hold corpses."
end

local function pickDestination(player, x, y)
    local picked = UIManager.getLastPicked()
    if picked and instanceof(picked, "IsoWorldInventoryObject") and
            SaucedCarts.safeIsCart(picked:getItem()) then
        return picked:getSquare(), picked:getItem()
    end

    -- Floor clicks are unambiguous only when one cart occupies the tile.
    local n, z = player:getPlayerNum(), player:getCurrentSquare():getZ()
    local square = getCell():getGridSquare(math.floor(screenToIsoX(n, x, y, z)),
        math.floor(screenToIsoY(n, x, y, z)), z)
    if not square then return nil end
    local objects, cart = square:getWorldObjects(), nil
    for i = 0, objects:size() - 1 do
        local item = objects:get(i):getItem()
        if SaucedCarts.safeIsCart(item) then
            if cart then return square, nil end
            cart = item
        end
    end
    return square, cart
end

local function validDestination(player, square, bounds, cart)
    if square:getZ() ~= bounds.z then return false, "Choose a trolley on the same floor." end
    if not cart then return false, "Select one parked trolley." end
    if not square:isFree(false) then return false, "The trolley tile is blocked." end
    return canLoad(cart)
end

local function renderDestination(player, cart, valid, ui)
    local label = "Select one parked trolley."
    if valid then
        label = SaucedCarts.getCartDisplayName(cart)
    elseif cart then
        local _, reason = ui:isDestinationValid(ui.hoverSquare)
        label = reason or label
    end
    local x, y = ui:getMouseX() + 16, ui:getMouseY() + 16
    ui:drawText(label, x + 1, y + 1, 0, 0, 0, 1, UIFont.Small)
    ui:drawText(label, x, y, 1, 1, 1, 1, UIFont.Small)
end

local function parked(job)
    local d, task = job.destination, job.task
    local square = getCell():getGridSquare(d.x, d.y, d.z)
    if not square or job.playerObj:getCurrentSquare():getZ() ~= d.z then return nil end
    local objects = square:getWorldObjects()
    for i = 0, objects:size() - 1 do
        local item = objects:get(i):getItem()
        if item == task.cart and item:getID() == task.cartId then return square end
    end
end

local function collect(player, bounds)
    local targets = {}
    for _, target in ipairs(corpses.collectTargets(player, bounds)) do
        local body = corpses.resolveTarget(player, target, {task = corpses})
        if body and body:isZombie() then table.insert(targets, target) end
    end
    return targets
end

local function resolve(player, target, job)
    if target.phase ~= "pickup" then return target end
    local body = corpses.resolveTarget(player, target, job)
    if body and body:isZombie() then return body end
end

local function corpseCount(cart)
    local items, count = cart:getItemContainer():getItems(), 0
    for i = 0, items:size() - 1 do
        if storage.isCorpseItem(items:get(i)) then count = count + 1 end
    end
    return count
end

local function queueLoad(job, target, square)
    local player, cart = job.playerObj, job.task.cart
    if not player:isDraggingCorpse() then return false, "blocked", lost end
    if player:getCurrentSquare() ~= square then
        if target.storageApproached or not square:isFree(false) then
            return false, "blocked", "Could not reach the trolley."
        end
        target.phase = "storageApproach"
        local walk = ISWalkToTimedAction:new(player, square)
        AreaTasks.PathRetry.watch(walk)
        return AreaTasks.queueActionSequence(job, target, walk)
    end

    -- Match Area Tasks storage delivery. SaucedCarts rejects fast-forward.
    if getGameSpeed() > 1 then
        local controls = UIManager.getSpeedControls()
        if controls then controls:SetCurrentGameSpeed(1) end
    end
    local action = ISCartLoadCorpseAction:new(player, cart)
    -- Guard only this instance. The manual action also accepts equipped carts.
    function action:isValid()
        return player:isDraggingCorpse() and parked(job) == square and
            player:getCurrentSquare() == square and storage.isEnabled() and
            ISCartLoadCorpseAction.isValid(self)
    end
    target.before = corpseCount(cart)
    return AreaTasks.queueActionSequence(job, target, action)
end

local function queueTarget(job, target, resolved)
    local player, cart = job.playerObj, job.task.cart
    local square = parked(job)
    if not square then return false, "blocked", moved end

    -- Single-player SaucedCarts commits inside perform(). Check receipt before
    -- capacity so a load filling the last slot still counts as completed.
    if target.phase == "dropTransition" then
        if corpseCount(cart) ~= target.before + 1 then return false, "blocked", failed end
        return corpses.queueTarget(job, target, resolved)
    end

    local fits, reason = canLoad(cart)
    if not fits then return false, "blocked", reason end
    if target.phase == "pickup" then return corpses.queueTarget(job, target, resolved) end
    if target.phase == "delivery" then return queueLoad(job, target, square) end

    -- The grab action ends before the engine settles into the drag state.
    if getTimestampMs() >= target.transitionDeadline then return false, "blocked", lost end
    if not player:isDraggingCorpse() then return false, "defer" end
    if not target.dragStateObserved or player:isPerformingGrappleGrabAnimation() then
        target.dragStateObserved = true
        return false, "defer"
    end
    target.phase = "delivery"
    return queueLoad(job, target, square)
end

local function cancelled(job, target, action, cancellation)
    if cancellation.pathFailed then return "blocked", "Could not reach the corpse or trolley." end
    if target.phase == "pickup" then
        return corpses.classifyCancellation(job, target, action, cancellation)
    end
    if not parked(job) then return "blocked", moved end
    if target.phase == "storageApproach" then return "blocked", "Could not reach the trolley." end
    local fits, reason = canLoad(job.task.cart)
    if not fits then return "blocked", reason end
    if not job.playerObj:isDraggingCorpse() then return "blocked", lost end
    if getGameSpeed and getGameSpeed() > 1 then return "blocked", "Load at normal game speed." end
    return "blocked", "Trolley loading interrupted."
end

-- The public registerTask wrapper forwards only the square. Bind the actual
-- clicked item to a per-job copy, as Area Tasks does for storage destinations.
local task
task = AreaTasks.Registry.register({
    id = "AreaTasksMoveCorpseToCart.toTrolley",
    category = corpses.category,
    title = "To Trolley",
    description = "Select zombie corpses, then click a parked trolley on the same floor.",
    needsDestination = true,
    isAvailable = available,
    validateAreaOnRelease = function(player, bounds)
        if #collect(player, bounds) == 0 then return false, "No zombie corpses in this area." end
        return true
    end,
    pickDestination = pickDestination,
    isDestinationValid = validDestination,
    renderDestination = renderDestination,
    onSelected = function(player, bounds, square, cart)
        local bound = {}
        for key, value in pairs(task) do bound[key] = value end
        bound.cart, bound.cartId = cart, cart:getID()
        return worker.start(bound, player, bounds, square)
    end,
    collectTargets = collect,
    resolveTarget = resolve,
    queueTarget = queueTarget,
    canContinue = corpses.canContinue,
    onStepCompleted = corpses.onStepCompleted,
    classifyStaleCancellation = true,
    inferStartedStaleCompletion = false,
    classifyCancellation = cancelled,
})
AreaTasks.Tasks.MoveCorpsesToTrolley = task

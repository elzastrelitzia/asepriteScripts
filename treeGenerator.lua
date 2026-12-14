local pc = app.pixelColor

-- pseudo-random generator (lcg)
local RNG = {}
RNG.__index = RNG

function RNG.new(seed)
	local self = setmetatable({}, RNG)
	self.state = seed % 4294967296
	if self.state == 0 then
		self.state = 1
	end
	return self
end

function RNG:next()
	self.state = (1664525 * self.state + 1013904223) % 4294967296
	return self.state
end

function RNG:range(lo, hi)
	return lo + (math.floor(self:next() / 65536) % (hi - lo + 1))
end

function RNG:float(lo, hi)
	return lo + (self:next() % 1000000) / 1000000 * (hi - lo)
end

-- helpers
local function dist2(x1, y1, x2, y2)
	local dx = x1 - x2
	local dy = y1 - y2
	return dx * dx + dy * dy
end

-- last generated layer uuid
local last_tree_uuid = nil

-- tree tones (outline / light / mid)
local TREE_TONES = {
	outline = { r = 77, g = 58, b = 22 },
	light = { r = 138, g = 107, b = 34 },
	mid = { r = 110, g = 84, b = 26 },
}

-- size base scale
local SIZE_BASE = { Tiny = 0.25, Small = 0.4, Medium = 0.6, Large = 1.0 }

-- build tree: returns offscreen Image(w, h, RGB)
local function build_tree(rng, base, k)
	local sk = base * k
	local out_w = math.floor(48 * sk)
	local out_h = math.floor(96 * sk)
	local image = Image(out_w, out_h, ColorMode.RGB)
	image:clear()

	-- warm-up RNG
	for _ = 1, 8 do
		rng:next()
	end

	-- design space 48x96
	local base_w, base_h = 48, 96
	local base_y = 89

	-- tone_grid[y][x] = tone key or nil
	local tone_grid = {}
	for y = 0, base_h - 1 do
		tone_grid[y] = {}
		for x = 0, base_w - 1 do
			tone_grid[y][x] = nil
		end
	end

	-- stamp circle into tone_grid
	local function stamp_circle(cx, cy, r)
		local r2 = r * r + 0.25
		local x_min = math.floor(cx - r)
		local x_max = math.ceil(cx + r)
		local y_min = math.floor(cy - r)
		local y_max = math.ceil(cy + r)
		for y = y_min, y_max do
			for x = x_min, x_max do
				if dist2(x, y, cx, cy) <= r2 then
					if x >= 0 and x < base_w and y >= 0 and y < base_h then
						tone_grid[y][x] = true
					end
				end
			end
		end
	end

	-- trunk
	local base_x = 24 + rng:float(-2, 2)
	local top_y = rng:float(7, 13)
	local lean = rng:float(-6, 6)
	local N = 24
	local trunk = {}
	for i = 0, N do
		local t = i / N
		local y = base_y + (top_y - base_y) * t
		local x = base_x + lean * t * t
		local r = 4.2 * (1 - t) ^ 0.7 + 0.9
		table.insert(trunk, { x = x, y = y, r = r })
	end
	-- connect trunk points
	for i = 2, #trunk do
		local p0 = trunk[i - 1]
		local p1 = trunk[i]
		local dist = math.sqrt(dist2(p0.x, p0.y, p1.x, p1.y))
		local steps = math.max(1, math.floor(dist * 3))
		for j = 0, steps do
			local t = j / steps
			local x = p0.x + (p1.x - p0.x) * t
			local y = p0.y + (p1.y - p0.y) * t
			local r = p0.r + (p1.r - p0.r) * t
			stamp_circle(x, y, r)
		end
	end

	-- roots
	local n_roots = rng:range(3, 5)
	for _ = 1, n_roots do
		local side = rng:float(-1, 1)
		local ang = math.rad(90 + side * 70)
		local length = rng:float(6, 10)
		local x = base_x
		local y = base_y + 1.5
		local r = 3.4
		local steps = math.floor(length * 3)
		for i = 0, steps - 1 do
			local t = i / steps
			ang = ang + rng:float(-0.05, 0.05)
			x = x + math.cos(ang) * length / steps
			y = y - math.sin(ang) * length / steps * -0.6
			local rr = math.max(0.5, r * (1 - t) ^ 0.6)
			stamp_circle(x, y, rr)
		end
	end

	-- branches
	local function branch(x, y, ang, length, r, depth)
		if depth > 3 or r < 0.5 or length < 3 then
			return
		end
		local steps = math.max(4, math.floor(length * 2.5))
		local curve = rng:float(-0.03, 0.03)
		local rr
		local fork_i = math.floor(steps * rng:float(0.45, 0.7))
		for i = 0, steps - 1 do
			local t = i / steps
			ang = ang + curve + rng:float(-0.015, 0.015)
			local seg = length / steps
			x = x + math.cos(ang) * seg
			y = y - math.sin(ang) * seg
			rr = math.max(0.5, r * (1 - 0.55 * t))
			stamp_circle(x, y, rr)
			if depth < 3 and i == fork_i then
				local child_r = rr * 0.68
				local side_s = rng:range(0, 1) * 2 - 1
				branch(x, y, ang + side_s * rng:float(0.6, 0.95), length * (1 - t) * 0.8, child_r, depth + 1)
			end
		end
		if depth < 3 and rng:float(0, 1) < 0.7 then
			branch(x, y, ang + rng:float(-0.2, 0.2), length * 0.3, rr * 0.7, depth + 1)
		end
	end

	-- main limbs
	local limbs = rng:range(3, 5)
	local heights = {}
	for _ = 1, limbs do
		table.insert(heights, rng:float(0.35, 0.92))
	end
	table.sort(heights)
	for kk, ht in ipairs(heights) do
		local idx = math.floor((1 - ht) * N)
		local p = trunk[idx + 1]
		local side = kk % 2 == 1 and 1 or -1
		local ang = math.rad(90) + side * rng:float(0.6, 1.1)
		branch(p.x, p.y, ang, rng:float(12, 18), math.max(1.2, p.r * 0.6), 0)
	end

	-- top leader
	local p = trunk[N + 1]
	branch(p.x, p.y, math.rad(90) + rng:float(-15, 15), rng:float(4, 7), 0.8, 3)

	-- classify pixels: outline / light / mid
	local sum_x = 0
	local count = 0
	for y = 0, base_h - 1 do
		for x = 0, base_w - 1 do
			if tone_grid[y][x] then
				sum_x = sum_x + x
				count = count + 1
			end
		end
	end
	local mean_x = count > 0 and sum_x / count or base_w / 2

	for y = 0, base_h - 1 do
		for x = 0, base_w - 1 do
			if not tone_grid[y][x] then
				goto continue
			end
			-- outline if touching transparent neighbor
			local is_outline = false
			for dy = -1, 1 do
				for dx = -1, 1 do
					if dx == 0 and dy == 0 then
						goto cont_d
					end
					local nx, ny = x + dx, y + dy
					if nx < 0 or nx >= base_w or ny < 0 or ny >= base_h then
						is_outline = true
					elseif tone_grid[ny][nx] == nil then
						is_outline = true
					end
					::cont_d::
				end
			end
			if is_outline then
				tone_grid[y][x] = "outline"
			elseif x < mean_x - 1.0 then
				tone_grid[y][x] = "light"
			else
				tone_grid[y][x] = "mid"
			end
			::continue::
		end
	end

	-- render: one output pixel per design cell
	for oy = 0, out_h - 1 do
		for ox = 0, out_w - 1 do
			local dx = (ox + 0.5) / sk
			local dy = (oy + 0.5) / sk
			local cx = math.floor(dx)
			local cy = math.floor(dy)
			if cx >= 0 and cx < base_w and cy >= 0 and cy < base_h then
				local t = tone_grid[cy][cx]
				if t ~= nil then
					local c = TREE_TONES[t]
					image:drawPixel(ox, oy, pc.rgba(c.r, c.g, c.b, 255))
				end
			end
		end
	end

	return image
end

-- stamp image into cel
local function stamp_into_cel(cel, image, ox, oy)
	local cimg = cel.image
	local w = image.width
	local h = image.height
	local sw = cimg.width
	local sh = cimg.height

	for y = 0, h - 1 do
		local dy = oy + y
		if dy < 0 or dy >= sh then
			goto continue_y
		end
		for x = 0, w - 1 do
			local dx = ox + x
			if dx < 0 or dx >= sw then
				goto continue_x
			end
			local pv = image:getPixel(x, y)
			if pc.rgbaA(pv) == 255 then
				cimg:drawPixel(dx, dy, pv)
			end
			::continue_x::
		end
		::continue_y::
	end
end

-- find layer by uuid
local function find_layer_by_uuid(sprite, uuid)
	if uuid == nil then
		return nil
	end
	for _, layer in ipairs(sprite.layers) do
		if layer.uuid == uuid then
			return layer
		end
	end
	return nil
end

-- generate tree into active sprite
local function generate_tree(settings, is_regenerate)
	local sprite = app.sprite
	if sprite == nil then
		app.alert({ title = "Tree Generator", text = "No active sprite. Open a sprite first.", buttons = { "OK" } })
		return false
	end

	local base = SIZE_BASE[settings.size] or 1.0
	local k = tonumber((settings.scale:gsub("x", ""))) or 1
	local w = math.floor(48 * base * k)
	local h = math.floor(96 * base * k)
	local rng = RNG.new(settings.seed)
	local image = build_tree(rng, base, k)

	app.transaction("Generate Tree", function()
		local layer
		if is_regenerate then
			layer = find_layer_by_uuid(sprite, last_tree_uuid)
		end
		if layer == nil then
			layer = sprite:newLayer()
			layer.name = "Dead Tree v1"
		end
		last_tree_uuid = layer.uuid

		layer.isVisible = true
		layer.opacity = 255
		if sprite.colorMode ~= ColorMode.INDEXED then
			layer.blendMode = BlendMode.NORMAL
		end

		local frame = app.frame
		if frame == nil or frame.sprite ~= sprite then
			frame = sprite.frames[1]
		end

		local cel = layer:cel(frame.frameNumber)
		if cel == nil then
			cel = sprite:newCel(layer, frame, Image(sprite.width, sprite.height, sprite.colorMode), Point(0, 0))
		else
			cel.image = Image(sprite.width, sprite.height, sprite.colorMode)
			cel.position = Point(0, 0)
		end

		local ox = math.floor((sprite.width - w) / 2)
		local oy = math.floor((sprite.height - h) / 2)
		if h > sprite.height then
			oy = sprite.height - h
		end

		stamp_into_cel(cel, image, ox, oy)
		app.refresh()
	end)

	return true
end

-- dialog
local function open_dialog()
	local dlg = Dialog({ title = "Tree Generator v1" })

	local current_seed = 1

	dlg:combobox({
		id = "size",
		label = "Tree Size:",
		option = "Large",
		options = { "Tiny", "Small", "Medium", "Large" },
	})

	dlg:combobox({
		id = "scale",
		label = "Scale:",
		option = "1x",
		options = { "1x", "2x", "3x", "4x" },
	})

	dlg:number({
		id = "seed",
		label = "Seed:",
		text = "1",
		decimals = 0,
		onchange = function()
			local v = tonumber(dlg.data.seed)
			if v then
				current_seed = v
			end
		end,
	})

	dlg:button({
		id = "randomize",
		text = "Randomize",
		onclick = function()
			local seed = math.random(0, 999999)
			dlg:modify({ id = "seed", text = tostring(seed) })
		end,
	})

	dlg:button({
		id = "generate",
		text = "Generate",
		onclick = function()
			generate_tree({
				seed = current_seed,
				scale = dlg.data.scale,
				size = dlg.data.size,
			})
		end,
	})

	dlg:button({
		id = "regenerate",
		text = "Regenerate",
		onclick = function()
			local data = dlg.data
			local new_seed = math.random(0, 999999)
			generate_tree({
				seed = new_seed,
				scale = data.scale,
				size = data.size,
			}, true)
			-- write new seed back
			dlg:modify({ id = "seed", text = tostring(new_seed) })
		end,
	})

	dlg:button({
		id = "close",
		text = "Close",
		onclick = function()
			dlg:close()
		end,
	})

	dlg:show({ wait = false })
end

open_dialog()

local pc = app.pixelColor

-- pseudo-random generator (lcg)
-- same seed + same settings => identical cloud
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
	return lo + (self:next() % (hi - lo + 1))
end

function RNG:float(lo, hi)
	return lo + (self:next() % 1000000) / 1000000 * (hi - lo)
end

-- color presets
local PRESETS = {
	{
		name = "Day",
		h = { r = 244, g = 251, b = 255 },
		b = { r = 188, g = 224, b = 253 },
		e = { r = 150, g = 203, b = 250 },
	},
	{
		name = "Sunset",
		h = { r = 255, g = 232, b = 194 },
		b = { r = 247, g = 169, b = 139 },
		e = { r = 201, g = 114, b = 138 },
	},
	{
		name = "Night",
		h = { r = 143, g = 163, b = 204 },
		b = { r = 86, g = 104, b = 143 },
		e = { r = 60, g = 74, b = 110 },
	},
}

local VARIATIONS = {
	{ name = "Tiny", w = 16, h = 10, puffs = { 1, 2 } },
	{ name = "Small", w = 32, h = 14, puffs = { 2, 3 } },
	{ name = "Medium", w = 72, h = 28, puffs = { 4, 6 } },
	{ name = "Long bank", w = 128, h = 28, puffs = { 8, 12 } },
	{ name = "Hero", w = 128, h = 60, puffs = { 3, 5 } },
}

local CLAMP_MIN_W, CLAMP_MAX_W = 8, 320
local CLAMP_MIN_H, CLAMP_MAX_H = 6, 180

-- helpers
local function clamp(v, lo, hi)
	if v < lo then
		return lo
	end
	if v > hi then
		return hi
	end
	return v
end

-- Track the last generated layer across clicks within one dialog session.
local last_cloud_uuid = nil
-- Last rendered preview image.
local preview_image = nil

-- cloud raster builder
local LAYOUTS = {
	Tiny = { { 0.55, 0.48 }, { 0.30, 0.30 } },
	Small = { { 0.45, 0.48 }, { 0.70, 0.34 }, { 0.22, 0.28 } },
	Medium = { { 0.42, 0.46 }, { 0.62, 0.36 }, { 0.25, 0.30 }, { 0.79, 0.23 }, { 0.11, 0.18 }, { 0.91, 0.14 } },
	["Long bank"] = {
		{ 0.30, 0.45 },
		{ 0.52, 0.38 },
		{ 0.70, 0.44 },
		{ 0.18, 0.30 },
		{ 0.41, 0.27 },
		{ 0.60, 0.25 },
		{ 0.83, 0.28 },
		{ 0.08, 0.19 },
		{ 0.89, 0.17 },
	},
	Hero = {
		{ 0.48, 0.47 },
		{ 0.66, 0.31 },
		{ 0.30, 0.28 },
		{ 0.80, 0.22 },
		{ 0.17, 0.19 },
		{ 0.90, 0.13 },
		{
			0.08,
			0.11,
		},
	},
}

local function build_cloud(w, h, variation, preset, rng)
	local image = Image(w, h, ColorMode.RGB)
	image:clear()

	local base_y = h - 1 -- flat baseline is the bottom row
	local r_max_global = math.min(math.floor((w - 2) / 2), math.floor(h / 1.7))
	local t = clamp(math.floor(h / 14), 1, 3)

	local layout = LAYOUTS[variation.name]
	if layout == nil then
		layout = LAYOUTS.Medium
	end

	-- tone_grid[y][x] = "h", "b", or "e", or nil when empty
	local tone_grid = {}
	for y = 0, base_y do
		tone_grid[y] = {}
		for x = 0, w - 1 do
			tone_grid[y][x] = nil
		end
	end

	local function inside(px, py, p)
		local dx = px - p.cx
		local dy = py - p.cy
		return dx * dx + dy * dy <= p.r * p.r + p.r * 0.8
	end

	-- Draw puffs back to front (list order); later puffs overwrite earlier ones.
	for _, spec in ipairs(layout) do
		local xf, rf = spec[1], spec[2]
		local r = math.floor(rf * h * rng:float(0.92, 1.08) + 0.5)
		r = math.max(2, math.min(r, r_max_global))
		local cx = math.floor(xf * w + rng:float(-0.03, 0.03) * w + 0.5)
		cx = math.max(r, math.min(cx, w - 1 - r))
		local cy = base_y - math.floor(r * 0.55 + 0.5)
		local p = { cx = cx, cy = cy, r = r }

		for x = cx - r, cx + r do
			if x >= 0 and x < w then
				-- Find the first y where inside(x, y), scanning from the top.
				local top_y = nil
				for y = 0, base_y do
					if inside(x, y, p) then
						top_y = y
						break
					end
				end
				if top_y ~= nil then
					for y = top_y, base_y do
						local belongs = (y > cy) or inside(x, y, p)
						if belongs then
							if y <= cy then
								local ay = y - t
								local above_inside = (ay >= 0) and inside(x, ay, p)
								if not above_inside then
									tone_grid[y][x] = "h"
								else
									tone_grid[y][x] = "b"
								end
							else
								-- y > cy: body only if the pixel is still empty.
								if tone_grid[y][x] == nil then
									tone_grid[y][x] = "b"
								end
							end
						end
					end
				end
			end
		end
	end

	-- Edge band: recolor existing pixels in the bottom rows to edge color.
	local bottom_rows = math.max(1, math.floor(h / 10))
	for y = base_y - bottom_rows + 1, base_y do
		if y >= 0 then
			for x = 0, w - 1 do
				if tone_grid[y][x] ~= nil then
					tone_grid[y][x] = "e"
				end
			end
		end
	end

	-- Draw final pixels.
	for y = 0, base_y do
		for x = 0, w - 1 do
			local tone = tone_grid[y][x]
			if tone ~= nil then
				local c = preset[tone]
				image:drawPixel(x, y, pc.rgba(c.r, c.g, c.b, 255))
			end
		end
	end

	return image
end

-- convert pixel to color mode
local function pixel_for_mode(pv, mode, palette, transparent_index)
	local a = pc.rgbaA(pv)
	if a == 0 then
		return nil
	end

	if mode == ColorMode.RGB then
		return pv
	elseif mode == ColorMode.GRAY then
		local r = pc.rgbaR(pv)
		local g = pc.rgbaG(pv)
		local b = pc.rgbaB(pv)
		local gray = math.floor(0.299 * r + 0.587 * g + 0.114 * b + 0.5)
		return pc.graya(gray, 255)
	elseif mode == ColorMode.INDEXED then
		-- Nearest palette color, never the transparent index.
		local r = pc.rgbaR(pv)
		local g = pc.rgbaG(pv)
		local b = pc.rgbaB(pv)
		local best_index = 0
		local best_d = nil
		local n = #palette
		for i = 0, n - 1 do
			if i ~= transparent_index then
				local c = palette:getColor(i)
				local dr = c.red - r
				local dg = c.green - g
				local db = c.blue - b
				local d = dr * dr + dg * dg + db * db
				if best_d == nil or d < best_d then
					best_d = d
					best_index = i
				end
			end
		end
		return best_index
	end
	return pv
end

-- stamp image into cel
local function stamp_into_cel(cel, image, ox, oy, mode, palette, transparent_index)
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
			local value = pixel_for_mode(pv, mode, palette, transparent_index)
			if value ~= nil then
				cimg:drawPixel(dx, dy, value)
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

-- generate cloud
-- generate => new layer; regenerate => replace last cel
local function generate_cloud(settings, is_regenerate)
	local sprite = app.sprite
	if sprite == nil then
		app.alert({ title = "Cloud Generator", text = "No active sprite. Open a sprite first.", buttons = { "OK" } })
		return false
	end

	-- Resolve variation by name (dialog data holds a string).
	local variation = nil
	for _, v in ipairs(VARIATIONS) do
		if v.name == settings.variation then
			variation = v
			break
		end
	end
	if variation == nil then
		variation = VARIATIONS[3]
	end -- Medium default

	local w = clamp(settings.width, CLAMP_MIN_W, CLAMP_MAX_W)
	local h = clamp(settings.height, CLAMP_MIN_H, CLAMP_MAX_H)

	local preset = nil
	for _, p in ipairs(PRESETS) do
		if p.name == settings.preset then
			preset = p
			break
		end
	end
	if preset == nil then
		preset = PRESETS[1]
	end

	local rng = RNG.new(settings.seed)
	local cloud = build_cloud(w, h, variation, preset, rng)

	app.transaction("Generate Cloud", function()
		local layer
		if is_regenerate then
			layer = find_layer_by_uuid(sprite, last_cloud_uuid)
		end
		if layer == nil then
			layer = sprite:newLayer()
			layer.name = "Cloud v1"
		end
		last_cloud_uuid = layer.uuid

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
			cel.image:clear() -- replace with clean image
		end

		-- Center cloud on canvas.
		local ox = math.floor((sprite.width - cloud.width) / 2)
		local oy = math.floor((sprite.height - cloud.height) / 2)

		local palette = nil
		local transparent_index = 0
		if sprite.colorMode == ColorMode.INDEXED then
			palette = sprite.palettes[1]
			transparent_index = sprite.transparentColor or 0
		end

		stamp_into_cel(cel, cloud, ox, oy, sprite.colorMode, palette, transparent_index)
		app.refresh()
	end)

	return true
end

-- build the preview image from dialog settings w/o sprite mutation
local function build_preview_image(settings)
	local variation = nil
	for _, v in ipairs(VARIATIONS) do
		if v.name == settings.variation then
			variation = v
			break
		end
	end
	if variation == nil then
		variation = VARIATIONS[3]
	end -- Medium default

	local w = clamp(settings.width, CLAMP_MIN_W, CLAMP_MAX_W)
	local h = clamp(settings.height, CLAMP_MIN_H, CLAMP_MAX_H)

	local preset = nil
	for _, p in ipairs(PRESETS) do
		if p.name == settings.preset then
			preset = p
			break
		end
	end
	if preset == nil then
		preset = PRESETS[1]
	end

	local rng = RNG.new(settings.seed)
	return build_cloud(w, h, variation, preset, rng)
end

-- redraw the preview from the current dialog values
local function rebuild_preview(dlg)
	preview_image = build_preview_image({
		variation = dlg.data.variation,
		width = tonumber(dlg.data.width) or 72,
		height = tonumber(dlg.data.height) or 28,
		preset = dlg.data.preset,
		seed = tonumber(dlg.data.seed) or 1,
	})
end

-- dialog
local function open_dialog()
	local dlg = Dialog({ title = "Cloud Generator v1" })

	dlg:canvas({
		id = "preview",
		width = 200,
		height = 112,
		onpaint = function(ev)
			local gc = ev.context
			gc.antialias = false
			if preview_image then
				local pw, ph = preview_image.width, preview_image.height
				local cw, ch = gc.width, gc.height
				local dw, dh = pw, ph
				if pw > cw or ph > ch then
					local scale = math.min(cw / pw, ch / ph)
					dw = math.floor(pw * scale + 0.5)
					dh = math.floor(ph * scale + 0.5)
				end
				local dx = math.floor((cw - dw) / 2)
				local dy = math.floor((ch - dh) / 2)
				gc:drawImage(preview_image, 0, 0, pw, ph, dx, dy, dw, dh)
			end
		end,
	})

	dlg:combobox({
		id = "variation",
		label = "Variation:",
		option = "Medium",
		options = { "Tiny", "Small", "Medium", "Long bank", "Hero" },
		onchange = function()
			local sel = dlg.data.variation
			local variation = nil
			for _, v in ipairs(VARIATIONS) do
				if v.name == sel then
					variation = v
					break
				end
			end
			if variation then
				dlg:modify({ id = "width", text = tostring(variation.w) })
				dlg:modify({ id = "height", text = tostring(variation.h) })
			end
			rebuild_preview(dlg)
			dlg:repaint()
		end,
	})

	dlg:number({
		id = "width",
		label = "Width:",
		text = "72",
		decimals = 0,
		onchange = function()
			rebuild_preview(dlg)
			dlg:repaint()
		end,
	})
	dlg:number({
		id = "height",
		label = "Height:",
		text = "28",
		decimals = 0,
		onchange = function()
			rebuild_preview(dlg)
			dlg:repaint()
		end,
	})

	dlg:combobox({
		id = "preset",
		label = "Color preset:",
		option = "Day",
		options = { "Day", "Sunset", "Night" },
		onchange = function()
			rebuild_preview(dlg)
			dlg:repaint()
		end,
	})

	dlg:number({
		id = "seed",
		label = "Seed:",
		text = "1",
		decimals = 0,
		onchange = function()
			rebuild_preview(dlg)
			dlg:repaint()
		end,
	})

	dlg:button({
		id = "randomize",
		text = "Randomize",
		onclick = function()
			local seed = math.random(0, 999999)
			dlg:modify({ id = "seed", text = tostring(seed) })
			rebuild_preview(dlg)
			dlg:repaint()
		end,
	})

	dlg:button({
		id = "generate",
		text = "Generate",
		onclick = function()
			local data = dlg.data
			generate_cloud({
				variation = data.variation,
				width = tonumber(data.width) or 72,
				height = tonumber(data.height) or 28,
				preset = data.preset,
				seed = tonumber(data.seed) or 1,
			})
			rebuild_preview(dlg)
			dlg:repaint()
		end,
	})

	dlg:button({
		id = "regenerate",
		text = "Regenerate",
		onclick = function()
			local data = dlg.data
			local new_seed = math.random(0, 999999)
			generate_cloud({
				variation = data.variation,
				width = tonumber(data.width) or 72,
				height = tonumber(data.height) or 28,
				preset = data.preset,
				seed = new_seed,
			}, true)
			-- Write new seed back to dialog.
			dlg:modify({ id = "seed", text = tostring(new_seed) })
			rebuild_preview(dlg)
			dlg:repaint()
		end,
	})

	dlg:button({
		id = "close",
		text = "Close",
		onclick = function()
			dlg:close()
		end,
	})

	-- Show the current settings in the preview before opening.
	rebuild_preview(dlg)

	dlg:show({ wait = false })
end

open_dialog()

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
	return lo + (math.floor(self:next() / 65536) % (hi - lo + 1))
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
		e = { r = 138, g = 190, b = 243 },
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

local SIZES = {
	{ name = "Tiny", w = 16, h = 10 },
	{ name = "Small", w = 32, h = 14 },
	{ name = "Medium", w = 72, h = 28 },
	{ name = "Large", w = 128, h = 60 },
}

local SIZES_SCALE = { Tiny = 0.2, Small = 0.3, Medium = 0.55, Large = 1 }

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
	Large = {
		{ 0.30, 0.45 },
		{ 0.52, 0.38 },
		{ 0.70, 0.44 },
		{ 0.18, 0.30 },
		{ 0.41, 0.27 },
		{ 0.60, 0.25 },
		{ 0.83, 0.28 },
		{ 0.08, 0.19 },
	},
}

-- Shared tone math for cumulus and cumulonimbus.
local function mix(c1, c2, s)
	return {
		r = math.floor(c1.r * (1 - s) + c2.r * s + 0.5),
		g = math.floor(c1.g * (1 - s) + c2.g * s + 0.5),
		b = math.floor(c1.b * (1 - s) + c2.b * s + 0.5),
	}
end

local M_DITHER = {
	{ 0, 8, 2, 10 },
	{ 12, 4, 14, 6 },
	{ 3, 11, 1, 9 },
	{ 15, 7, 13, 5 },
}

-- Returns a tone value 0..4 from surface normal (dx, dy) lit from direction (lx, ly).
local function lobe_tone(dx, dy, lx, ly)
	local l = lx * dx + ly * dy
	local v = 2 + math.max(0, l - 0.35) * 2.4 + math.min(0, l + 0.15) * 1.5
	return math.max(0, math.min(4, v))
end

-- Smooth tone grid, box-blur each non-nil cell with its 4 orthogonal neighbors,
-- run for `passes` iterations on a fresh copy each time (no bleed between passes).
local function smooth_tone(tone_grid, w, h, passes)
	for _ = 1, passes do
		local nt = {}
		for y = 0, h - 1 do
			nt[y] = {}
			for x = 0, w - 1 do
				local v = tone_grid[y][x]
				if v ~= nil then
					local s, n = v, 1
					for _, d in ipairs({ { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }) do
						local nx, ny = x + d[1], y + d[2]
						if nx >= 0 and nx < w and ny >= 0 and ny < h and tone_grid[ny][nx] ~= nil then
							s = s + tone_grid[ny][nx]
							n = n + 1
						end
					end
					for _, d in ipairs({ { 1, 1 }, { 1, -1 }, { -1, 1 }, { -1, -1 } }) do
						local nx, ny = x + d[1], y + d[2]
						if nx >= 0 and nx < w and ny >= 0 and ny < h and tone_grid[ny][nx] ~= nil then
							s = s + tone_grid[ny][nx] * 0.7
							n = n + 0.7
						end
					end
					nt[y][x] = s / n
				else
					nt[y][x] = nil
				end
			end
		end
		tone_grid = nt
	end
	return tone_grid
end

local function build_cloud(w, h, size, preset, rng, shade, light_random, light_angle)
	local image = Image(w, h, ColorMode.RGB)
	image:clear()

	-- Light direction are mostly from above, slight random lean per seed (or u can input manual).
	local angle
	if light_random then
		angle = rng:float(-math.pi * 0.35, math.pi * 0.35) - math.pi / 2
	else
		rng:next() -- consume one rng call so manual mode keeps rng stream in sync with random mode
		angle = clamp(light_angle, -63, 63) * math.pi / 180 - math.pi / 2
	end
	local lx = math.cos(angle)
	local ly = math.sin(angle)

	local base_y = h - 1 -- flat baseline is the bottom row
	local r_max_global = math.min(math.floor((w - 2) / 2), math.floor(h / 1.7))

	local layout = LAYOUTS[size.name]
	if layout == nil then
		layout = LAYOUTS.Medium
	end

	-- tone_grid[y][x] = tone value 0..4, or nil when empty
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

	-- Compute puffs first (same rng order, same r/cx/cy formulas), don't draw yet.
	local puffs = {}
	for _, spec in ipairs(layout) do
		local xf, rf = spec[1], spec[2]
		local r = math.floor(rf * h * rng:float(0.92, 1.08) + 0.5)
		r = math.max(2, math.min(r, r_max_global))
		local cx = math.floor(xf * w + rng:float(-0.03, 0.03) * w + 0.5)
		cx = math.max(r, math.min(cx, w - 1 - r))
		local cy = base_y - math.floor(r * 0.55 + 0.5)
		table.insert(puffs, { cx = cx, cy = cy, r = r })
	end

	-- Rounded ends: leftmost/rightmost puffs sit on the baseline.
	local a = nil
	local z = nil
	for _, p in ipairs(puffs) do
		if a == nil or p.cx < a.cx then
			a = p
		end
		if z == nil or p.cx > z.cx then
			z = p
		end
	end
	if a and z then
		a.cy = base_y
		z.cy = base_y
		local a_push = math.floor(a.r * 0.7 + 0.5)
		local z_push = math.floor(z.r * 0.7 + 0.5)
		for _, p in ipairs(puffs) do
			if p ~= a and p ~= z then
				local lo = a.cx - a.r + p.r + a_push
				local hi = z.cx + z.r - p.r - z_push
				if lo > hi then
					p.cx = math.floor((lo + hi) / 2)
				else
					p.cx = clamp(p.cx, lo, hi)
				end
			end
		end
	end

	-- Draw the puff list in original order (back to front).
	for _, p in ipairs(puffs) do
		for x = p.cx - p.r, p.cx + p.r do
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
						local belongs = (y > p.cy) or inside(x, y, p)
						if belongs then
							local dx = (x - p.cx) / p.r
							local dy_raw = (y - p.cy) / p.r
							local dy = math.min(dy_raw, 1.0)
							local v = lobe_tone(dx, dy, lx, ly)
							tone_grid[y][x] = v
						end
					end
				end
			end
		end
	end

	-- Smooth tone seams between adjacent puffs.
	tone_grid = smooth_tone(tone_grid, w, base_y + 1, 3)

	-- Color ramp: {e, mix(b,e,0.5), b, mix(b,h,0.5), h}
	local ramp = {
		preset.e,
		mix(preset.b, preset.e, 0.5),
		preset.b,
		mix(preset.b, preset.h, 0.5),
		preset.h,
	}

	-- Draw final pixels.
	for y = 0, base_y do
		for x = 0, w - 1 do
			local t = tone_grid[y][x]
			if t ~= nil then
				local i
				if shade then
					i = math.floor(t)
					if i < 4 and t - i > 0.3 + 0.4 * (M_DITHER[y % 4 + 1][x % 4 + 1] + 0.5) / 16 then
						i = i + 1
					end
				else
					i = math.floor(t + 0.5)
				end
				local c = ramp[i + 1]
				image:drawPixel(x, y, pc.rgba(c.r, c.g, c.b, 255))
			end
		end
	end

	return image
end

-- cumulonimbus cloud builder (procedurally grown thundercloud)
local function build_cumulonimbus(size, preset, rng, shade, k, light_random, light_angle)
	local s = SIZES_SCALE[size.name] * k
	local W = 128
	local BASE = 101
	local w = math.floor(128 * s)
	local h = math.floor(104 * s)
	local image = Image(w, h, ColorMode.RGB)
	image:clear()

	-- Warm-up RNG so small seeds behave alike.
	for _ = 1, 8 do
		rng:next()
	end

	-- Light direction are mostly from above, slight random lean per seed (or u can input manual).
	local angle
	if light_random then
		angle = rng:float(-math.pi * 0.35, math.pi * 0.35) - math.pi / 2
	else
		rng:next() -- consume one rng call so manual mode keeps rng stream in sync with random mode
		angle = clamp(light_angle, -63, 63) * math.pi / 180 - math.pi / 2
	end
	local lx = math.cos(angle)
	local ly = math.sin(angle)

	-- U(a,b) = rng:float(a,b); random() = rng:float(0,1); randint(a,b) = rng:range(a,b)
	local function U(a, b)
		return rng:float(a, b)
	end
	local function random()
		return rng:float(0, 1)
	end
	local function randint(a, b)
		return rng:range(a, b)
	end
	local function choice(list)
		return list[rng:range(1, #list)]
	end

	local main = {}
	local n = choice({ 1, 2, 2, 3 })
	local xs = { 64 + U(-14, 14) }
	for _ = 1, n - 1 do
		table.insert(xs, xs[1] + choice({ -1, 1 }) * U(18, 34))
	end

	for i, x0 in ipairs(xs) do
		local top = (i == 1) and U(14, 34) or U(36, 70)
		local r = (i == 1) and U(17, 23) or U(12, 18)
		local x = x0
		local y = BASE - r * 0.8
		local drift = U(-0.5, 0.5)
		while true do
			table.insert(main, { x, y, r })
			if y - r <= top then
				break
			end
			y = y - r * U(0.5, 0.85)
			x = x + drift * r * 0.6 + U(-0.45, 0.45) * r
			r = math.max(8, r * U(0.72, 1.05))
			x = math.max(r + 10, math.min(W - r - 10, x))
			y = math.max(r + 8, y)
		end
		if i == 1 and random() < 0.35 then
			local side = choice({ -1, 1 })
			for side_k = 1, randint(3, 6) do
				local rr = U(6, 11)
				local sx = math.max(rr + 4, math.min(W - rr - 4, x + side * side_k * U(5, 10) + U(-4, 4)))
				local sy = math.max(rr + 5, y - r * 0.3 + U(-4, 4))
				table.insert(main, { sx, sy, rr })
			end
		end
	end

	-- Bottom row circles.
	local bx = U(8, 22)
	while bx < W - 8 do
		local r = U(8, 15)
		table.insert(main, { math.max(r + 1, math.min(W - r - 1, bx)), BASE - r * U(0.2, 0.6), r })
		bx = bx + r * U(0.8, 1.5)
	end

	table.sort(main, function(a, b)
		if a[2] ~= b[2] then
			return a[2] < b[2]
		end
		return a[1] < b[1]
	end)

	-- tone_grid[y][x] = tone value 0..4, or nil when empty
	local tone_grid = {}
	for y = 0, h - 1 do
		tone_grid[y] = {}
		for x = 0, w - 1 do
			tone_grid[y][x] = nil
		end
	end

	local function lobe(cx, cy, r, boost, edge)
		local cx_s = cx * s
		local cy_s = cy * s
		local r_s = r * s
		for px = math.floor(cx_s - r_s) - 1, math.floor(cx_s + r_s) + 1 do
			for py = math.floor(cy_s - r_s) - 1, math.floor(cy_s + r_s) + 1 do
				local dx, dy = (px - cx_s) / r_s, (py - cy_s) / r_s
				local q = dx * dx + dy * dy
				if q <= 1 and 0 <= px and px < w and 0 <= py and py < h then
					local gval
					if not shade then
						gval = 0
					else
						gval = (-(px / s - 64) / 64 * 0.5 - (py / s - 50) / 50 * 0.8)
					end
					local l = lx * dx + ly * dy
					local v = lobe_tone(dx, dy, lx, ly) + boost + gval
					v = math.max(0, math.min(4, v))
					local existing = tone_grid[py][px]
					if existing ~= nil and q > 0.75 then
						if l < 0 then
							v = (v + existing) / 2
						end
					end
					if not (edge and existing ~= nil) then
						tone_grid[py][px] = v
					end
				end
			end
		end
	end

	for _, c in ipairs(main) do
		local cx, cy, r = c[1], c[2], c[3]
		lobe(cx, cy, r, 0)
		for _ = 1, randint(3, 5) do
			local a = U(math.pi * 0.85, math.pi * 2.15)
			local cr = r * U(0.3, 0.55)
			local px = cx + math.cos(a) * (r - cr * 0.35)
			local py = cy + math.sin(a) * (r - cr * 0.35)
			lobe(px, py, cr, U(-0.1, 0.15))
			for _ = 1, randint(2, 4) do
				local b = a + U(-1.1, 1.1)
				local gr = math.max(1.3, cr * U(0.22, 0.42))
				lobe(px + math.cos(b) * cr * 0.95, py + math.sin(b) * cr * 0.95, gr, U(0, 0.3), true)
			end
		end
	end

	-- Smooth tone seams between adjacent lobes.
	tone_grid = smooth_tone(tone_grid, w, h, 2)

	-- Color ramp: {e, mix(b,e,0.5), b, mix(b,h,0.5), h} (shared)
	local ramp = {
		preset.e,
		mix(preset.b, preset.e, 0.5),
		preset.b,
		mix(preset.b, preset.h, 0.5),
		preset.h,
	}

	-- Draw final pixels here.
	for y = 0, h - 1 do
		for x = 0, w - 1 do
			local t = tone_grid[y][x]
			if t ~= nil then
				local i = math.floor(t)
				if i < 4 and t - i > 0.3 + 0.4 * (M_DITHER[y % 4 + 1][x % 4 + 1] + 0.5) / 16 then
					i = i + 1
				end
				local c = ramp[i + 1]
				image:drawPixel(x, y, pc.rgba(c.r, c.g, c.b, 255))
			end
		end
	end

	return image
end

-- wispy (cirrus) cloud builder 0.0.1
local function build_wispy(size, preset, rng, shade, k)
	local s = SIZES_SCALE[size.name] * k
	local w = math.floor(128 * s)
	local h = math.floor(40 * s)
	local image = Image(w, h, ColorMode.RGB)
	image:clear()

	-- Warm-up RNG so small seeds behave alike.
	for _ = 1, 8 do
		rng:next()
	end

	-- U(a,b) = rng:float(a,b)
	local function U(a, b)
		return rng:float(a, b)
	end

	-- Light direction is ignored for wispy clouds; no RNG calls for it.
	-- (Light has no visual effect on flat, non-volumetric streaks.)

	local noise_cache = {}
	local function vn(u, v, cell, ch)
		local gx = u / cell
		local gy = v / cell
		local xi = math.floor(gx)
		local yi = math.floor(gy)
		local fx = gx - xi
		local fy = gy - yi
		local sx = fx * fx * (3 - 2 * fx)
		local sy = fy * fy * (3 - 2 * fy)
		local function get(gxi, gyi)
			local key = gxi .. "," .. gyi .. "," .. cell .. "," .. ch
			local val = noise_cache[key]
			if val == nil then
				val = rng:float(-1, 1)
				noise_cache[key] = val
			end
			return val
		end
		local v00 = get(xi, yi)
		local v10 = get(xi + 1, yi)
		local v01 = get(xi, yi + 1)
		local v11 = get(xi + 1, yi + 1)
		local top = v00 + (v10 - v00) * sx
		local bottom = v01 + (v11 - v01) * sx
		return top + (bottom - top) * sy
	end

	-- tone_grid[y][x] = tone value 0..4, or nil when empty
	local tone_grid = {}
	for y = 0, h - 1 do
		tone_grid[y] = {}
		for x = 0, w - 1 do
			tone_grid[y][x] = nil
		end
	end

	local n_strands = rng:range(3, 5)
	for si = 1, n_strands do
		local base_y = U(6, 34)
		local x0 = U(-10, 20)
		local x1 = U(108, 138)
		local thick = U(2.5, 5)
		local wavecell = U(18, 30)
		local k1, k2, k3 = si * 11 + 1, si * 11 + 2, si * 11 + 3
		local length = x1 - x0

		for ix = 0, w - 1 do
			local xd = (ix + 0.5) / s
			if xd < x0 or xd > x1 then
				goto continue_xi
			end
			local u = (xd - x0) / length
			local taper = math.min(1, u * 5, (1 - u) * 5)
			if taper <= 0 then
				goto continue_xi
			end
			local y_c = base_y + vn(xd, 0, wavecell, k1) * 4 + vn(xd, 0, wavecell * 0.4, k2) * 1.5
			local th = thick * taper * (0.6 + 0.4 * vn(xd, 0, 10, k3))
			th = math.max(0.4, th)
			if th < 0.35 then
				goto continue_xi
			end
			for iy = 0, h - 1 do
				local yd = (iy + 0.5) / s
				local cov = math.min(1.0, th - math.abs(yd - y_c) + 0.5)
				if cov <= 0.08 then
					goto continue_yy
				end
				local d = math.abs(yd - y_c) / math.max(th, 0.01)
				local v = 2.6 - d * 2.0 + vn(xd, yd, 6, k3 + 50) * 0.4
				v = math.max(0, math.min(4, v))
				if cov < 0.9 then
					local thresh = (M_DITHER[iy % 4 + 1][ix % 4 + 1] + 0.5) / 16
					if cov < thresh then
						goto continue_yy
					end
				end
				local existing = tone_grid[iy][ix]
				if existing == nil or v > existing then
					tone_grid[iy][ix] = v
				end
				::continue_yy::
			end
			::continue_xi::
		end
	end

	-- Color ramp: {e, mix(b,e,0.5), b, mix(b,h,0.5), h} (shared)
	local ramp = {
		preset.e,
		mix(preset.b, preset.e, 0.5),
		preset.b,
		mix(preset.b, preset.h, 0.5),
		preset.h,
	}

	-- Draw final pixels.
	for y = 0, h - 1 do
		for x = 0, w - 1 do
			local t = tone_grid[y][x]
			if t ~= nil then
				local i
				if shade then
					i = math.floor(t)
					if i < 4 and t - i > 0.3 + 0.4 * (M_DITHER[y % 4 + 1][x % 4 + 1] + 0.5) / 16 then
						i = i + 1
					end
				else
					i = math.floor(t + 0.5)
				end
				local c = ramp[i + 1]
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

-- resolve size, variation and preset from dialog settings (shared by generate and preview)
local function resolve_cloud_settings(settings)
	local size = nil
	for _, s in ipairs(SIZES) do
		if s.name == settings.size then
			size = s
			break
		end
	end
	if size == nil then
		size = SIZES[3]
	end -- Medium default

	local variation = settings.variation
	if variation ~= "Cumulus" and variation ~= "Cumulonimbus" and variation ~= "Wispy" then
		variation = "Cumulus"
	end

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

	local scale = settings.scale
	if
		scale ~= "1x"
		and scale ~= "1.5x"
		and scale ~= "2x"
		and scale ~= "2.5x"
		and scale ~= "3x"
		and scale ~= "4x"
		and scale ~= "Fit"
	then
		scale = "1x"
	end

	return size, variation, preset, scale
end

local function compute_scale(scale, size, variation, sprite)
	if scale == "Fit" then
		if sprite == nil then
			return 1
		end
		local base_w, base_h
		if variation == "Cumulonimbus" then
			base_w = 128 * SIZES_SCALE[size.name]
			base_h = 104 * SIZES_SCALE[size.name]
		elseif variation == "Wispy" then
			base_w = 128 * SIZES_SCALE[size.name]
			base_h = 40 * SIZES_SCALE[size.name]
		else
			base_w = size.w
			base_h = size.h
		end
		return math.min(sprite.width / base_w, sprite.height / base_h)
	end
	return tonumber((scale:gsub("x", "")))
end

-- generate cloud
-- generate => new layer; regenerate => replace last cel
local function generate_cloud(settings, is_regenerate)
	local sprite = app.sprite
	if sprite == nil then
		app.alert({ title = "Cloud Generator", text = "No active sprite. Open a sprite first.", buttons = { "OK" } })
		return false
	end

	local size, variation, preset, scale = resolve_cloud_settings(settings)

	local rng = RNG.new(settings.seed)
	local k = compute_scale(scale, size, variation, sprite)
	local cloud
	if variation == "Cumulonimbus" then
		cloud = build_cumulonimbus(size, preset, rng, settings.shade, k, settings.light_random, settings.light_angle)
	elseif variation == "Wispy" then
		cloud = build_wispy(size, preset, rng, settings.shade, k)
	else
		local w = math.floor(size.w * k)
		local h = math.floor(size.h * k)
		cloud = build_cloud(w, h, size, preset, rng, settings.shade, settings.light_random, settings.light_angle)
	end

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
			cel.image = Image(sprite.width, sprite.height, sprite.colorMode)
			cel.position = Point(0, 0)
		end

		-- Center cloud on canvas.
		local ox = math.floor((sprite.width - cloud.width) / 2)
		local oy = math.floor((sprite.height - cloud.height) / 2)
		if cloud.height > sprite.height then
			oy = sprite.height - cloud.height
		end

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
	local size, variation, preset, scale = resolve_cloud_settings(settings)
	local rng = RNG.new(settings.seed)
	local k = compute_scale(scale, size, variation, app.sprite)
	if variation == "Cumulonimbus" then
		return build_cumulonimbus(size, preset, rng, settings.shade, k, settings.light_random, settings.light_angle)
	elseif variation == "Wispy" then
		return build_wispy(size, preset, rng, settings.shade, k)
	end
	local w = math.floor(size.w * k)
	local h = math.floor(size.h * k)
	return build_cloud(w, h, size, preset, rng, settings.shade, settings.light_random, settings.light_angle)
end

-- redraw the preview from the current dialog values
local function rebuild_preview(dlg)
	preview_image = build_preview_image({
		size = dlg.data.size,
		variation = dlg.data.variation,
		preset = dlg.data.preset,
		seed = tonumber(dlg.data.seed) or 1,
		shade = dlg.data.shade,
		scale = dlg.data.scale,
		light_random = dlg.data.light_random,
		light_angle = tonumber(dlg.data.light_angle) or 0,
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
		option = "Cumulus",
		options = { "Cumulus", "Cumulonimbus", "Wispy" },
		onchange = function()
			rebuild_preview(dlg)
			dlg:repaint()
		end,
	})

	dlg:combobox({
		id = "size",
		label = "Cloud Size:",
		option = "Medium",
		options = { "Tiny", "Small", "Medium", "Large" },
		onchange = function()
			rebuild_preview(dlg)
			dlg:repaint()
		end,
	})

	dlg:combobox({
		id = "scale",
		label = "Scale:",
		option = "1x",
		options = { "1x", "1.5x", "2x", "2.5x", "3x", "4x", "Fit" },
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

	dlg:check({
		id = "shade",
		label = "Shade:",
		text = "Bottom shade",
		selected = true,
		onclick = function()
			rebuild_preview(dlg)
			dlg:repaint()
		end,
	})

	dlg:check({
		id = "light_random",
		label = "Light:",
		text = "Random direction",
		selected = true,
		onclick = function()
			rebuild_preview(dlg)
			dlg:repaint()
		end,
	})

	dlg:number({
		id = "light_angle",
		label = "Light direction (°):",
		text = "0",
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
				size = data.size,
				variation = data.variation,
				preset = data.preset,
				seed = tonumber(data.seed) or 1,
				shade = data.shade,
				scale = data.scale,
				light_random = data.light_random,
				light_angle = tonumber(data.light_angle) or 0,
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
				size = data.size,
				variation = data.variation,
				preset = data.preset,
				seed = new_seed,
				shade = data.shade,
				scale = data.scale,
				light_random = data.light_random,
				light_angle = tonumber(data.light_angle) or 0,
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

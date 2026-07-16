--!native
--!strict

-- Renders a black hole into an EditableImage.

local AssetService = game:GetService("AssetService")

local math_abs = math.abs
local math_acos = math.acos
local math_atan2 = math.atan2
local math_clamp = math.clamp
local math_cos = math.cos
local math_exp = math.exp
local math_floor = math.floor
local math_log = math.log
local math_max = math.max
local math_min = math.min
local math_pow = math.pow
local math_sign = math.sign
local math_sin = math.sin
local math_sqrt = math.sqrt

local buffer_create = buffer.create
local buffer_copy = buffer.copy
local buffer_readf32 = buffer.readf32
local buffer_readu8 = buffer.readu8
local buffer_writef32 = buffer.writef32
local buffer_writeu8 = buffer.writeu8
local bit32_band = bit32.band
local bit32_bxor = bit32.bxor

local PI = math.pi
local TAU = PI * 2.0
local INVERSE_255 = 1.0 / 255.0
local MAX_DISTANCE = 10000.0
local MIN_STEP = 0.01
local MAX_STEP = 1.2
local EPSILON = 1e-8
local NOISE_SIZE = 256
local NOISE_MASK = 255
local NOISE_BUFFER_BYTES = NOISE_SIZE * NOISE_SIZE
local SHADOW_POINT_COUNT = 64

export type Settings = {
	mass: number,
	spin: number,
	diskDensity: number,
	diskTemperature: number,
	zoom: number,
	lensingStrength: number,
	frameDraggingStrength: number,
	diskSize: number,
	diskScaleHeight: number,
	maxRaySteps: number,

	cameraOrbitX: number,
	cameraOrbitY: number,
	cameraPositionX: number,
	cameraPositionY: number,
	cameraPositionZ: number,
	cameraQuaternionX: number,
	cameraQuaternionY: number,
	cameraQuaternionZ: number,
	cameraQuaternionW: number,

	showRedshift: boolean,
	showKerrShadow: boolean,
	debugUV: boolean,
	lowQuality: boolean,

	enableLensing: boolean,
	enableDisk: boolean,
	enableDoppler: boolean,
	enableStars: boolean,
	enablePhotonGlow: boolean,
	enableJets: boolean,
	enableRedshift: boolean,

	polarizationEnabled: boolean,
	stokesIntensity: number,
	stokesQ: number,
	stokesU: number,
	stokesV: number,
	plungeEnvelopeScale: number,
}

export type BlackHoleRenderer = {
	Width: number,
	Height: number,
	Pixels: buffer,
	Image: EditableImage,
	Noise: buffer,
	BlueNoise: buffer,
	ShadowCurve: buffer,
	Origin: Vector2,
	ImageSize: Vector2,
	PreparedMass: number,
	PreparedSpin: number,

	Prepare: (self: BlackHoleRenderer, settings: Settings) -> (),
	Clear: (self: BlackHoleRenderer, red: number?, green: number?, blue: number?, alpha: number?) -> (),
	RenderTile: (self: BlackHoleRenderer, startX: number, startY: number, endX: number, endY: number, timeSeconds: number, settings: Settings) -> (),
	RenderFull: (self: BlackHoleRenderer, timeSeconds: number, settings: Settings) -> (),
	Upload: (self: BlackHoleRenderer) -> (),
	UploadRegion: (self: BlackHoleRenderer, startX: number, startY: number, width: number, height: number, compactPixels: buffer) -> (),
	CopyCompactTile: (self: BlackHoleRenderer, startX: number, startY: number, width: number, height: number, compactPixels: buffer) -> (),
	Destroy: (self: BlackHoleRenderer) -> (),
}

local BlackHoleRenderer = {} :: any
BlackHoleRenderer.__index = BlackHoleRenderer

local function saturate(x: number): number
	return math_clamp(x, 0.0, 1.0)
end

local function smoothstep(edge0: number, edge1: number, x: number): number
	local denominator = edge1 - edge0
	if math_abs(denominator) < EPSILON then
		return if x < edge0 then 0.0 else 1.0
	end
	local interpolation = math_clamp((x - edge0) / denominator, 0.0, 1.0)
	return interpolation * interpolation * (3.0 - 2.0 * interpolation)
end

local function normalize3(x: number, y: number, z: number): (number, number, number)
	local invLength = 1.0 / math_sqrt(math_max(EPSILON, x * x + y * y + z * z))
	return x * invLength, y * invLength, z * invLength
end

local function rotatePair(firstValue: number, secondValue: number, sine: number, cosine: number): (number, number)
	return firstValue * cosine - secondValue * sine, firstValue * sine + secondValue * cosine
end

local function quaternionRotate(
	quaternionX: number,
	quaternionY: number,
	quaternionZ: number,
	quaternionW: number,
	vectorX: number,
	vectorY: number,
	vectorZ: number
): (number, number, number)
	local firstCrossX = quaternionY * vectorZ - quaternionZ * vectorY
	local firstCrossY = quaternionZ * vectorX - quaternionX * vectorZ
	local firstCrossZ = quaternionX * vectorY - quaternionY * vectorX

	local temporaryX = firstCrossX + quaternionW * vectorX
	local temporaryY = firstCrossY + quaternionW * vectorY
	local temporaryZ = firstCrossZ + quaternionW * vectorZ

	local secondCrossX = quaternionY * temporaryZ - quaternionZ * temporaryY
	local secondCrossY = quaternionZ * temporaryX - quaternionX * temporaryZ
	local secondCrossZ = quaternionX * temporaryY - quaternionY * temporaryX
	return vectorX + 2.0 * secondCrossX, vectorY + 2.0 * secondCrossY, vectorZ + 2.0 * secondCrossZ
end

local function createNoise(seedValue: number, blue: boolean): buffer
	local result = buffer_create(NOISE_BUFFER_BYTES)
	local seed = seedValue
	for index = 0, NOISE_BUFFER_BYTES - 1 do
		seed = (seed * 1664525.0 + 1013904223.0) % 4294967296.0
		local value = math_floor((seed / 4294967296.0) * 255.0)
		if blue then
			local scramble = math_floor(index * 73.0 + (index / NOISE_SIZE) * 151.0)
			value = bit32_band(bit32_bxor(scramble, value), 255)
		end
		buffer_writeu8(result, index, value)
	end
	return result
end

local SHARED_NOISE = createNoise(1917, false)
local SHARED_BLUE_NOISE = createNoise(7331, true)

local function sampleNoiseTexture(noiseBuffer: buffer, x: number, y: number): number
	-- Sample repeating noise.
	local integerX = math_floor(x)
	local integerY = math_floor(y)
	local fractionX = x - integerX
	local fractionY = y - integerY

	local leftX = bit32_band(integerX, NOISE_MASK)
	local topY = bit32_band(integerY, NOISE_MASK)
	local rightX = bit32_band(integerX + 1, NOISE_MASK)
	local bottomY = bit32_band(integerY + 1, NOISE_MASK)

	local topRow = topY * NOISE_SIZE
	local bottomRow = bottomY * NOISE_SIZE
	local topLeft = buffer_readu8(noiseBuffer, topRow + leftX) * INVERSE_255
	local topRight = buffer_readu8(noiseBuffer, topRow + rightX) * INVERSE_255
	local bottomLeft = buffer_readu8(noiseBuffer, bottomRow + leftX) * INVERSE_255
	local bottomRight = buffer_readu8(noiseBuffer, bottomRow + rightX) * INVERSE_255
	local topBlend = topLeft + (topRight - topLeft) * fractionX
	local bottomBlend = bottomLeft + (bottomRight - bottomLeft) * fractionX
	return topBlend + (bottomBlend - topBlend) * fractionY
end

local function hash3(noiseBuffer: buffer, x: number, y: number, z: number): number
	local stride = z * 37.0
	return sampleNoiseTexture(noiseBuffer, x + stride, y + stride)
end

local function noise3(noiseBuffer: buffer, x: number, y: number, z: number): number
	local ix = math_floor(x)
	local iy = math_floor(y)
	local iz = math_floor(z)
	local fx = x - ix
	local fy = y - iy
	local fz = z - iz

	fx = fx * fx * (3.0 - 2.0 * fx)
	fy = fy * fy * (3.0 - 2.0 * fy)
	fz = fz * fz * (3.0 - 2.0 * fz)

	local corner000 = hash3(noiseBuffer, ix, iy, iz)
	local corner100 = hash3(noiseBuffer, ix + 1.0, iy, iz)
	local corner010 = hash3(noiseBuffer, ix, iy + 1.0, iz)
	local corner110 = hash3(noiseBuffer, ix + 1.0, iy + 1.0, iz)
	local corner001 = hash3(noiseBuffer, ix, iy, iz + 1.0)
	local corner101 = hash3(noiseBuffer, ix + 1.0, iy, iz + 1.0)
	local corner011 = hash3(noiseBuffer, ix, iy + 1.0, iz + 1.0)
	local corner111 = hash3(noiseBuffer, ix + 1.0, iy + 1.0, iz + 1.0)

	local xBlend00 = corner000 + (corner100 - corner000) * fx
	local xBlend10 = corner010 + (corner110 - corner010) * fx
	local xBlend01 = corner001 + (corner101 - corner001) * fx
	local xBlend11 = corner011 + (corner111 - corner011) * fx
	local yBlend0 = xBlend00 + (xBlend10 - xBlend00) * fy
	local yBlend1 = xBlend01 + (xBlend11 - xBlend01) * fy
	return yBlend0 + (yBlend1 - yBlend0) * fz
end

local function fractalNoise4(noiseBuffer: buffer, x: number, y: number, z: number): number
	local total = 0.0
	local amplitude = 0.5
	for _ = 1, 4 do
		total += amplitude * noise3(noiseBuffer, x, y, z)
		x *= 2.0
		y *= 2.0
		z *= 2.0
		amplitude *= 0.5
	end
	return total
end

local function adaptiveFractalNoise(noiseBuffer: buffer, x: number, y: number, z: number, octaves: number): number
	local total = 0.5 * noise3(noiseBuffer, x, y, z)
	if octaves >= 2 then
		x *= 2.0
		y *= 2.0
		z *= 2.0
		total += 0.25 * noise3(noiseBuffer, x, y, z)
	end
	if octaves >= 3 then
		x *= 2.0
		y *= 2.0
		z *= 2.0
		total += 0.125 * noise3(noiseBuffer, x, y, z)
	end
	return total
end

local function blackbody(temperature: number): (number, number, number)
	local scaledTemperature = math_max(temperature, 1.0) / 100.0
	local red: number
	local green: number
	local blue: number

	if scaledTemperature <= 66.0 then
		red = 255.0
		green = 99.4708025861 * math_log(scaledTemperature) - 161.1195681661
		if scaledTemperature <= 19.0 then
			blue = 0.0
		else
			blue = 138.5177312231 * math_log(scaledTemperature - 10.0) - 305.0447927307
		end
	else
		red = 329.698727446 * math_pow(scaledTemperature - 60.0, -0.1332047592)
		green = 288.1221695283 * math_pow(scaledTemperature - 60.0, -0.0755148492)
		blue = 255.0
	end

	red = math_pow(math_max(red * INVERSE_255, 0.0), 2.2)
	green = math_pow(math_max(green * INVERSE_255, 0.0), 2.2)
	blue = math_pow(math_max(blue * INVERSE_255, 0.0), 2.2)
	return red, green, blue
end

local function starColor(colorIndex: number): (number, number, number)
	local colorIndex = math_clamp(colorIndex, -0.4, 2.0)
	if colorIndex < 0.0 then
		return 0.6, 0.7, 1.0
	elseif colorIndex < 0.3 then
		return 0.85, 0.88, 1.0
	elseif colorIndex < 0.6 then
		return 1.0, 0.96, 0.9
	elseif colorIndex < 1.0 then
		return 1.0, 0.85, 0.6
	end
	return 1.0, 0.6, 0.4
end

local function starfield(
	noiseBuffer: buffer,
	dirX: number,
	dirY: number,
	dirZ: number,
	timeSeconds: number
): (number, number, number)
	local outR = 0.0
	local outG = 0.0
	local outB = 0.0

	local cellX = math_floor(dirX * 200.0)
	local cellY = math_floor(dirY * 200.0)
	local cellZ = math_floor(dirZ * 200.0)
	local starNoise = hash3(noiseBuffer, cellX, cellY, cellZ)
	if starNoise > 0.998 then
		local brightness = math_pow(starNoise, 10.0) * 2.0
		local colorIndex = hash3(noiseBuffer, cellX + 127.1, cellY + 127.1, cellZ + 127.1) * 2.4 - 0.4
		local twinkleNoise = hash3(noiseBuffer, cellX + 73.7, cellY + 73.7, cellZ + 73.7)
		local twinkle = 0.85 + 0.15 * math_sin(timeSeconds * (3.0 + twinkleNoise * 2.0))
		local starRed, starGreen, starBlue = starColor(colorIndex)
		local scale = brightness * twinkle
		outR = starRed * scale
		outG = starGreen * scale
		outB = starBlue * scale
	end

	cellX = math_floor(dirX * 500.0)
	cellY = math_floor(dirY * 500.0)
	cellZ = math_floor(dirZ * 500.0)
	starNoise = hash3(noiseBuffer, cellX, cellY, cellZ)
	if starNoise > 0.996 then
		local brightness = math_pow(starNoise, 20.0) * 1.5
		local colorIndex = hash3(noiseBuffer, cellX + 217.3, cellY + 217.3, cellZ + 217.3) * 2.4 - 0.4
		local starRed, starGreen, starBlue = starColor(colorIndex)
		outR += starRed * brightness
		outG += starGreen * brightness
		outB += starBlue * brightness
	end

	local drift = timeSeconds * 0.01
	local nebula = fractalNoise4(noiseBuffer, dirX * 2.0 + drift, dirY * 2.0 + drift, dirZ * 2.0 + drift) * 0.03
	local nebulaLength = math_abs(nebula)
	outR += nebula * 0.2 + 0.05 * nebulaLength
	outG += nebula * 0.3 + 0.02 * nebulaLength
	outB += nebula * 0.5 + 0.05 * nebulaLength
	return outR, outG, outB
end

local function isShadowEllipse(impactX: number, impactY: number, criticalX: number, criticalY: number): boolean
	local normalizedX = impactX / math_max(EPSILON, criticalX)
	local normalizedY = impactY / math_max(EPSILON, criticalY)
	return math_sqrt(normalizedX * normalizedX + normalizedY * normalizedY) < 1.0
end

local function kerrRadius(positionX: number, positionY: number, positionZ: number, spinParameter: number): number
	local spinSquared = spinParameter * spinParameter
	local distanceSquared = positionX * positionX + positionY * positionY + positionZ * positionZ
	local radialTerm = distanceSquared - spinSquared
	local discriminant = radialTerm * radialTerm + 4.0 * spinSquared * positionY * positionY
	local kerrRadiusSquared = 0.5 * (radialTerm + math_sqrt(math_max(0.0, discriminant)))
	return math_sqrt(math_max(EPSILON, kerrRadiusSquared))
end

local function kerrHorizon(mass: number, spinA: number): number
	return mass + math_sqrt(math_max(0.0, mass * mass - spinA * spinA))
end

local function kerrISCO(mass: number, spinA: number): number
	local normalizedSpin = spinA / mass
	local absSpin = math_abs(math_clamp(normalizedSpin, -0.9999, 0.9999))
	local oneMinus = math_pow(1.0 - absSpin * absSpin, 1.0 / 3.0)
	local iscoZ1 = 1.0 + oneMinus * (math_pow(1.0 + absSpin, 1.0 / 3.0) + math_pow(1.0 - absSpin, 1.0 / 3.0))
	local iscoZ2 = math_sqrt(3.0 * absSpin * absSpin + iscoZ1 * iscoZ1)
	local spinDirection = math_sign(spinA)
	if spinDirection == 0.0 then
		spinDirection = 1.0
	end
	return mass * (3.0 + iscoZ2 - spinDirection * math_sqrt(math_max(0.0, (3.0 - iscoZ1) * (3.0 + iscoZ1 + 2.0 * iscoZ2))))
end

local function kerrPhotonSphere(mass: number, spinA: number): number
	local normalizedSpin = math_clamp(spinA / mass, -0.9999, 0.9999)
	local angle = (2.0 / 3.0) * math_acos(math_clamp(-normalizedSpin, -1.0, 1.0))
	return 2.0 * mass * (1.0 + math_cos(angle))
end

local function kerrPhotonSphereRetro(mass: number, spinA: number): number
	local normalizedSpin = math_clamp(spinA / mass, -0.9999, 0.9999)
	local angle = (2.0 / 3.0) * math_acos(math_clamp(normalizedSpin, -1.0, 1.0))
	return 2.0 * mass * (1.0 + math_cos(angle))
end

local function kerrShadowRadius(mass: number, spinA: number): number
	local normalized = math_abs(spinA / mass)
	if normalized < 0.001 then
		return 3.0 * math_sqrt(3.0) * mass
	end
	local prograde = kerrPhotonSphere(mass, math_abs(spinA))
	local retrograde = kerrPhotonSphereRetro(mass, math_abs(spinA))
	return math_sqrt(prograde * retrograde) * math_sqrt(3.0)
end

local function kerrErgosphere(mass: number, spinA: number, cosTheta: number): number
	return mass + math_sqrt(math_max(0.0, mass * mass - spinA * spinA * cosTheta * cosTheta))
end

local function kerrAcceleration(
	positionX: number,
	positionY: number,
	positionZ: number,
	velocityX: number,
	velocityY: number,
	velocityZ: number,
	mass: number,
	spinParameter: number,
	frameDraggingStrength: number
): (number, number, number, number)
	local spinSquared = spinParameter * spinParameter
	local distanceSquared = positionX * positionX + positionY * positionY + positionZ * positionZ
	local radialTerm = distanceSquared - spinSquared
	local discriminant = radialTerm * radialTerm + 4.0 * spinSquared * positionY * positionY
	local kerrRadiusSquared = 0.5 * (radialTerm + math_sqrt(math_max(0.0, discriminant)))
	local kerrRadialDistance = math_sqrt(math_max(EPSILON, kerrRadiusSquared))

	local sigma = kerrRadiusSquared + spinSquared * (positionY * positionY / math_max(EPSILON, kerrRadiusSquared))

	local angularMomentumX = positionY * velocityZ - positionZ * velocityY
	local angularMomentumY = positionZ * velocityX - positionX * velocityZ
	local angularMomentumZ = positionX * velocityY - positionY * velocityX
	local effectiveAngularMomentumY = angularMomentumY - spinParameter
	local effectiveAngularMomentumSquared = effectiveAngularMomentumY * effectiveAngularMomentumY + angularMomentumX * angularMomentumX + angularMomentumZ * angularMomentumZ

	local inverseRadius = 1.0 / kerrRadialDistance
	local inverseRadiusSquared = inverseRadius * inverseRadius
	local inverseRadiusFourth = inverseRadiusSquared * inverseRadiusSquared
	local sigmaRatio = kerrRadiusSquared / math_max(EPSILON, sigma)
	local positionLengthInv = 1.0 / math_sqrt(math_max(EPSILON, distanceSquared))
	local radialForce = (
		mass * inverseRadiusSquared * sigmaRatio
		+ 3.0 * mass * math_max(0.0, effectiveAngularMomentumSquared) * inverseRadiusFourth * sigmaRatio
	)
	local accelerationX = -positionX * positionLengthInv * radialForce
	local accelerationY = -positionY * positionLengthInv * radialForce
	local accelerationZ = -positionZ * positionLengthInv * radialForce

	local denominator = kerrRadialDistance * kerrRadiusSquared + spinSquared * kerrRadialDistance
	local frameDragRate = (2.0 * mass * spinParameter / math_max(EPSILON, denominator)) * frameDraggingStrength
	accelerationX += velocityZ * frameDragRate
	accelerationZ -= velocityX * frameDragRate
	return accelerationX, accelerationY, accelerationZ, frameDragRate
end

local function sampleAccretionDisk(
	noiseBuffer: buffer,
	positionX: number,
	positionY: number,
	positionZ: number,
	previousX: number,
	previousY: number,
	previousZ: number,
	velocityX: number,
	velocityY: number,
	velocityZ: number,
	innerStableOrbitRadius: number,
	mass: number,
	spinParameter: number,
	normalizedSpin: number,
	diskOuterRadius: number,
	diskScaleHeight: number,
	diskTemperature: number,
	diskDensity: number,
	stepSize: number,
	timeSeconds: number,
	enableDoppler: boolean,
	accumulatedRed: number,
	accumulatedGreen: number,
	accumulatedBlue: number,
	accumulatedAlpha: number
): (number, number, number, number)
	local crossedEquator = previousY * positionY < 0.0
	local sampleX = positionX
	local sampleY = positionY
	local sampleZ = positionZ
	if crossedEquator then
		local interpolation = math_abs(previousY) / math_max(0.0001, math_abs(previousY) + math_abs(positionY))
		sampleX = previousX + (positionX - previousX) * interpolation
		sampleY = previousY + (positionY - previousY) * interpolation
		sampleZ = previousZ + (positionZ - previousZ) * interpolation
	end

	local sampleRadius = math_sqrt(sampleX * sampleX + sampleY * sampleY + sampleZ * sampleZ)
	local effectiveScaleHeight = math_min(diskScaleHeight, 0.450)
	local diskHeight = sampleRadius * effectiveScaleHeight
	if not ((math_abs(sampleY) < diskHeight or crossedEquator) and sampleRadius > innerStableOrbitRadius and sampleRadius < diskOuterRadius) then
		return accumulatedRed, accumulatedGreen, accumulatedBlue, accumulatedAlpha
	end

	local massSquareRoot = math_sqrt(mass)
	local spinDirection = math_sign(normalizedSpin + 1e-8)
	local phaseAngularVelocity = (spinDirection * massSquareRoot) / (sampleRadius * math_sqrt(sampleRadius) + spinParameter * massSquareRoot)
	local angle = phaseAngularVelocity * timeSeconds * 1.2
	local sine = math_sin(angle)
	local cosine = math_cos(angle)
	local noiseX, noiseZ = rotatePair(sampleX, sampleZ, sine, cosine)
	noiseX *= 0.75
	local noiseY = sampleY * 0.75
	noiseZ *= 0.75

	local turbulence = noise3(noiseBuffer, noiseX, noiseY, noiseZ) * 0.5
	turbulence += noise3(noiseBuffer, noiseX * 2.5, noiseY * 2.5, noiseZ * 2.5) * 0.25

	local samplesHeight = sampleRadius * effectiveScaleHeight
	local heightFalloff = math_exp(-math_abs(sampleY) / math_max(0.001, samplesHeight * 0.25))
	local radialFalloff = smoothstep(diskOuterRadius, innerStableOrbitRadius, sampleRadius)
	local baseDensity = turbulence * heightFalloff * radialFalloff
	if baseDensity <= 0.001 then
		return accumulatedRed, accumulatedGreen, accumulatedBlue, accumulatedAlpha
	end

	local radiusSquared = sampleRadius * sampleRadius
	local orbitalAngularVelocity = (spinDirection * massSquareRoot) / (sampleRadius * math_sqrt(sampleRadius) + spinParameter * massSquareRoot)
	local metricTT = -(1.0 - 2.0 * mass / sampleRadius)
	local metricTPhi = -2.0 * mass * spinParameter / sampleRadius
	local metricPhiPhi = radiusSquared + spinParameter * spinParameter + 2.0 * mass * spinParameter * spinParameter / sampleRadius
	local timeVelocitySquared = -(metricTT + 2.0 * orbitalAngularVelocity * metricTPhi + orbitalAngularVelocity * orbitalAngularVelocity * metricPhiPhi)
	local timeVelocity = 1.0 / math_sqrt(math_max(1e-6, timeVelocitySquared))
	local photonAngularMomentum = positionZ * velocityX - positionX * velocityZ
	local dopplerDelta = 1.0 / math_max(0.01, timeVelocity * (1.0 - orbitalAngularVelocity * photonAngularMomentum))
	local beamingFactor = if enableDoppler then math_max(0.01, math_pow(dopplerDelta, 3.5)) else 1.0

	local iscoRatio = math_clamp(innerStableOrbitRadius / sampleRadius, 0.0, 1.0)
	local noTorque = math_max(0.0, 1.0 - math_sqrt(iscoRatio))
	local radialTemperatureGradient = math_pow(iscoRatio, 0.75) * math_pow(noTorque, 0.25)
	local observedTemperature = diskTemperature * radialTemperatureGradient * dopplerDelta
	local diskRed, diskGreen, diskBlue = blackbody(observedTemperature)
	diskRed *= beamingFactor
	diskGreen *= beamingFactor
	diskBlue *= beamingFactor

	local density = baseDensity * diskDensity * 0.12 * stepSize
	local remainingOpacity = 1.0 - accumulatedAlpha
	accumulatedRed += diskRed * density * remainingOpacity
	accumulatedGreen += diskGreen * density * remainingOpacity
	accumulatedBlue += diskBlue * density * remainingOpacity
	accumulatedAlpha += density
	return accumulatedRed, accumulatedGreen, accumulatedBlue, accumulatedAlpha
end

local function sampleJets(
	noiseBuffer: buffer,
	positionX: number,
	positionY: number,
	positionZ: number,
	velocityX: number,
	velocityY: number,
	velocityZ: number,
	horizon: number,
	stepSize: number,
	timeSeconds: number,
	accumulatedRed: number,
	accumulatedGreen: number,
	accumulatedBlue: number,
	accumulatedAlpha: number
): (number, number, number, number)
	local verticalDistance = math_abs(positionY)
	if verticalDistance <= horizon * 1.8 or verticalDistance >= MAX_DISTANCE * 0.8 then
		return accumulatedRed, accumulatedGreen, accumulatedBlue, accumulatedAlpha
	end

	local radialDistance = math_sqrt(positionX * positionX + positionZ * positionZ)
	local jetWidth = 1.0 + verticalDistance * 0.15
	if radialDistance >= jetWidth * 2.0 then
		return accumulatedRed, accumulatedGreen, accumulatedBlue, accumulatedAlpha
	end

	local radialFalloff = math_exp(-(radialDistance * radialDistance) / (jetWidth * 0.5))
	local lengthFalloff = math_exp(-verticalDistance * 0.05)
	local flowPosition = positionY * 2.0 - timeSeconds * 8.0
	local noiseValue = noise3(noiseBuffer, positionX * 0.5, flowPosition * 0.5, positionZ * 0.5) * 0.6
	noiseValue += noise3(noiseBuffer, positionX * 1.5, flowPosition * 1.5, positionZ * 1.5) * 0.4
	local jetDensity = radialFalloff * lengthFalloff * math_max(0.0, noiseValue - 0.2)
	if jetDensity <= 0.001 then
		return accumulatedRed, accumulatedGreen, accumulatedBlue, accumulatedAlpha
	end

	local jetVelocity = if positionY >= 0.0 then 0.92 else -0.92
	local cosTheta = (if jetVelocity >= 0.0 then -velocityY else velocityY)
	local speedFraction = math_abs(jetVelocity)
	local lorentzFactor = 1.0 / math_sqrt(1.0 - speedFraction * speedFraction)
	local dopplerFactor = 1.0 / (lorentzFactor * (1.0 - speedFraction * cosTheta))
	local beamingFactor = math_pow(dopplerFactor, 3.5)
	local emissionScale = jetDensity * 0.05 * beamingFactor * stepSize
	local remainingOpacity = 1.0 - accumulatedAlpha
	accumulatedRed += 0.4 * emissionScale * remainingOpacity
	accumulatedGreen += 0.7 * emissionScale * remainingOpacity
	accumulatedBlue += 1.0 * emissionScale * remainingOpacity
	accumulatedAlpha += jetDensity * 0.05 * stepSize
	return accumulatedRed, accumulatedGreen, accumulatedBlue, accumulatedAlpha
end

local function acesChannel(value: number): number
	local numerator = value * (2.51 * value + 0.03)
	local denominator = value * (2.43 * value + 0.59) + 0.14
	return math_clamp(numerator / denominator, 0.0, 1.0)
end

local function writeRGBA(output: buffer, offset: number, red: number, green: number, blue: number): ()
	buffer_writeu8(output, offset, math_floor(saturate(red) * 255.0 + 0.5))
	buffer_writeu8(output, offset + 1, math_floor(saturate(green) * 255.0 + 0.5))
	buffer_writeu8(output, offset + 2, math_floor(saturate(blue) * 255.0 + 0.5))
	buffer_writeu8(output, offset + 3, 255)
end

local function shadowGuideDistance(
	curve: buffer,
	pointX: number,
	pointY: number,
	count: number
): number
	local minimumDistanceSquared = 1e20
	local lastIndex = count - 1
	for index = 0, lastIndex - 1 do
		local offsetA = index * 8
		local offsetB = (index + 1) * 8
		local pointAX = buffer_readf32(curve, offsetA)
		local pointAY = buffer_readf32(curve, offsetA + 4)
		local pointBX = buffer_readf32(curve, offsetB)
		local pointBY = buffer_readf32(curve, offsetB + 4)
		local pointOffsetX = pointX - pointAX
		local pointOffsetY = pointY - pointAY
		local segmentX = pointBX - pointAX
		local segmentY = pointBY - pointAY
		local denominator = segmentX * segmentX + segmentY * segmentY
		local segmentAmount = if denominator > EPSILON then math_clamp((pointOffsetX * segmentX + pointOffsetY * segmentY) / denominator, 0.0, 1.0) else 0.0
		local nearestOffsetX = pointOffsetX - segmentX * segmentAmount
		local nearestOffsetY = pointOffsetY - segmentY * segmentAmount
		minimumDistanceSquared = math_min(minimumDistanceSquared, nearestOffsetX * nearestOffsetX + nearestOffsetY * nearestOffsetY)
	end

	if count > 2 then
		local lastOffset = lastIndex * 8
		local pointAX = buffer_readf32(curve, lastOffset)
		local pointAY = buffer_readf32(curve, lastOffset + 4)
		local pointBX = buffer_readf32(curve, 0)
		local pointBY = buffer_readf32(curve, 4)
		local pointOffsetX = pointX - pointAX
		local pointOffsetY = pointY - pointAY
		local segmentX = pointBX - pointAX
		local segmentY = pointBY - pointAY
		local denominator = segmentX * segmentX + segmentY * segmentY
		local segmentAmount = if denominator > EPSILON then math_clamp((pointOffsetX * segmentX + pointOffsetY * segmentY) / denominator, 0.0, 1.0) else 0.0
		local nearestOffsetX = pointOffsetX - segmentX * segmentAmount
		local nearestOffsetY = pointOffsetY - segmentY * segmentAmount
		minimumDistanceSquared = math_min(minimumDistanceSquared, nearestOffsetX * nearestOffsetX + nearestOffsetY * nearestOffsetY)
	end
	return math_sqrt(minimumDistanceSquared)
end

local function renderKernel(
	output: buffer,
	outputStridePixels: number,
	absoluteWidth: number,
	absoluteHeight: number,
	startX: number,
	startY: number,
	endX: number,
	endY: number,
	destinationX: number,
	destinationY: number,
	timeSeconds: number,
	settings: Settings,
	noiseBuffer: buffer,
	blueNoiseBuffer: buffer,
	shadowCurve: buffer
): ()
	-- Cache settings.
	local mass = math_max(settings.mass, 0.0001)
	local spinNormalized = math_clamp(settings.spin, -0.9999, 0.9999)
	local spinA = spinNormalized * mass
	local schwarzschildRadius = mass * 2.0
	local horizon = kerrHorizon(mass, spinA)
	local photonSphere = kerrPhotonSphere(mass, spinA)
	local isco = kerrISCO(mass, spinA)
	local absoluteSpin = math_abs(spinNormalized)
	local diskOuter = math_max(mass * settings.diskSize, isco * 1.1)
	local diskScaleHeight = settings.diskScaleHeight
	local diskDensity = settings.diskDensity
	local diskTemperature = settings.diskTemperature
	local lensingStrength = settings.lensingStrength
	local frameDraggingStrength = settings.frameDraggingStrength
	local maxSteps = math_min(math_floor(settings.maxRaySteps), 500)

	local enableLensing = settings.enableLensing
	local enableDisk = settings.enableDisk
	local enableDoppler = settings.enableDoppler
	local enableStars = settings.enableStars
	local enablePhotonGlow = settings.enablePhotonGlow
	local enableJets = settings.enableJets
	local enableRedshift = settings.enableRedshift
	local showRedshift = settings.showRedshift
	local showKerrShadow = settings.showKerrShadow
	local debugUV = settings.debugUV
	local lowQuality = settings.lowQuality
	local polarizationEnabled = settings.polarizationEnabled
	local plungeEnvelopeScale = settings.plungeEnvelopeScale

	local minResolution = math_min(absoluteWidth, absoluteHeight)
	local inverseMinResolution = 1.0 / minResolution

	local cameraPositionX = settings.cameraPositionX
	local cameraPositionY = settings.cameraPositionY
	local cameraPositionZ = settings.cameraPositionZ
	local hasQuaternionCamera = cameraPositionX * cameraPositionX + cameraPositionY * cameraPositionY + cameraPositionZ * cameraPositionZ > 1e-6
	local quaternionX = settings.cameraQuaternionX
	local quaternionY = settings.cameraQuaternionY
	local quaternionZ = settings.cameraQuaternionZ
	local quaternionW = settings.cameraQuaternionW

	local cameraOriginX = 0.0
	local cameraOriginY = 0.0
	local cameraOriginZ = -settings.zoom
	local pitchAngle = (settings.cameraOrbitY - 0.5) * PI
	local yawAngle = (settings.cameraOrbitX - 0.5) * TAU
	local pitchSine = math_sin(pitchAngle)
	local pitchCosine = math_cos(pitchAngle)
	local yawSine = math_sin(yawAngle)
	local yawCosine = math_cos(yawAngle)
	cameraOriginY, cameraOriginZ = rotatePair(cameraOriginY, cameraOriginZ, pitchSine, pitchCosine)
	cameraOriginX, cameraOriginZ = rotatePair(cameraOriginX, cameraOriginZ, yawSine, yawCosine)

	local stokesIntensity = settings.stokesIntensity
	local stokesQ = settings.stokesQ
	local stokesU = settings.stokesU
	local polarizationMix = 0.0
	local polarizationR = 0.0
	local polarizationG = 0.0
	local polarizationB = 0.0
	if polarizationEnabled then
		local intensity = math_max(stokesIntensity, 1e-4)
		local linearDegree = math_clamp(math_sqrt(stokesQ * stokesQ + stokesU * stokesU) / intensity, 0.0, 1.0)
		local chi = 0.5 * math_atan2(stokesU, stokesQ)
		local hue = chi / PI + 0.5
		polarizationR = 0.5 + 0.5 * math_cos(TAU * hue)
		polarizationG = 0.5 + 0.5 * math_cos(TAU * (hue + 1.0 / 3.0))
		polarizationB = 0.5 + 0.5 * math_cos(TAU * (hue + 2.0 / 3.0))
		polarizationMix = linearDegree * 0.4
	end

	for absoluteY = startY, endY - 1 do
		-- Flip the image vertically.
		local fragY = absoluteHeight - absoluteY - 0.5
		local uvY = (fragY - 0.5 * absoluteHeight) * inverseMinResolution
		local destinationRow = (destinationY + absoluteY - startY) * outputStridePixels

		for absoluteX = startX, endX - 1 do
			local fragX = absoluteX + 0.5
			local uvX = (fragX - 0.5 * absoluteWidth) * inverseMinResolution
			local outputOffset = (destinationRow + destinationX + absoluteX - startX) * 4

			if debugUV then
				writeRGBA(output, outputOffset, uvX + 0.5, uvY + 0.5, 0.0)
				continue
			end

			local rayOriginX: number
			local rayOriginY: number
			local rayOriginZ: number
			local rayDirectionX: number
			local rayDirectionY: number
			local rayDirectionZ: number

			if hasQuaternionCamera then
				rayOriginX = cameraPositionX
				rayOriginY = cameraPositionY
				rayOriginZ = cameraPositionZ
				rayDirectionX, rayDirectionY, rayDirectionZ = normalize3(uvX, uvY, 1.2)
				rayDirectionX, rayDirectionY, rayDirectionZ = quaternionRotate(
					quaternionX,
					quaternionY,
					quaternionZ,
					quaternionW,
					rayDirectionX,
					rayDirectionY,
					rayDirectionZ
				)
			else
				rayOriginX = cameraOriginX
				rayOriginY = cameraOriginY
				rayOriginZ = cameraOriginZ
				rayDirectionX, rayDirectionY, rayDirectionZ = normalize3(uvX, uvY, 1.5)
				rayDirectionY, rayDirectionZ = rotatePair(rayDirectionY, rayDirectionZ, pitchSine, pitchCosine)
				rayDirectionX, rayDirectionZ = rotatePair(rayDirectionX, rayDirectionZ, yawSine, yawCosine)
			end

			if lowQuality then
				local backgroundR, backgroundG, backgroundB = starfield(
					noiseBuffer,
					rayDirectionX,
					rayDirectionY,
					rayDirectionZ,
					timeSeconds
				)
				local crossX = rayOriginY * rayDirectionZ - rayOriginZ * rayDirectionY
				local crossY = rayOriginZ * rayDirectionX - rayOriginX * rayDirectionZ
				local crossZ = rayOriginX * rayDirectionY - rayOriginY * rayDirectionX
				local impact = math_sqrt(crossX * crossX + crossY * crossY + crossZ * crossZ)
				local shadow = smoothstep(horizon * 1.2, horizon * 0.9, impact)
				local ring = math_exp(-math_abs(impact - photonSphere) * 12.0) * 0.8
				local diskMask = smoothstep(isco * 2.0, isco, impact) * (1.0 - smoothstep(isco, isco * 0.8, impact))
				local finalR = backgroundR * (1.0 - shadow) + 0.3 * ring + 1.0 * diskMask * 0.6
				local finalG = backgroundG * (1.0 - shadow) + 0.6 * ring + 0.7 * diskMask * 0.6
				local finalB = backgroundB * (1.0 - shadow) + 1.0 * ring + 0.3 * diskMask * 0.6
				writeRGBA(
					output,
					outputOffset,
					math_pow(math_max(finalR, 0.0), 0.4545),
					math_pow(math_max(finalG, 0.0), 0.4545),
					math_pow(math_max(finalB, 0.0), 0.4545)
				)
				continue
			end

			local positionX = rayOriginX
			local positionY = rayOriginY
			local positionZ = rayOriginZ
			local velocityX = rayDirectionX
			local velocityY = rayDirectionY
			local velocityZ = rayDirectionZ

			local originLength = math_sqrt(rayOriginX * rayOriginX + rayOriginY * rayOriginY + rayOriginZ * rayOriginZ)
			if originLength < horizon * 1.5 then
				local originInv = 1.0 / math_max(EPSILON, originLength)
				rayOriginX *= originInv * horizon * 1.5
				rayOriginY *= originInv * horizon * 1.5
				rayOriginZ *= originInv * horizon * 1.5
				positionX = rayOriginX
				positionY = rayOriginY
				positionZ = rayOriginZ
				originLength = horizon * 1.5
			end

			local accumR = 0.0
			local accumG = 0.0
			local accumB = 0.0
			local accumAlpha = 0.0
			local hitHorizon = false
			local maxRedshift = 0.0
			local redshiftInitialized = false
			local photonCrossings = 0

			local blueNoiseX = bit32_band(absoluteX, NOISE_MASK)
			local blueNoiseY = bit32_band(absoluteY, NOISE_MASK)
			local blueNoise = buffer_readu8(blueNoiseBuffer, blueNoiseY * NOISE_SIZE + blueNoiseX) * INVERSE_255
			positionX += velocityX * blueNoise * MIN_STEP
			positionY += velocityY * blueNoise * MIN_STEP
			positionZ += velocityZ * blueNoise * MIN_STEP

			local previousYForCrossings = positionY
			local crossX = rayOriginY * rayDirectionZ - rayOriginZ * rayDirectionY
			local crossY = rayOriginZ * rayDirectionX - rayOriginX * rayDirectionZ
			local crossZ = rayOriginX * rayDirectionY - rayOriginY * rayDirectionX
			local impactParameter = math_sqrt(crossX * crossX + crossY * crossY + crossZ * crossZ)
			if impactParameter < horizon * 0.9 then
				hitHorizon = true
			end

			for _ = 1, maxSteps do
				local previousX = positionX
				local previousY = positionY
				local previousZ = positionZ
				local radius = math_sqrt(positionX * positionX + positionY * positionY + positionZ * positionZ)

				if radius < horizon * 1.15 then
					hitHorizon = true
					break
				end
				if radius > MAX_DISTANCE then
					break
				end

				local distanceFactor = 1.0 + radius * 0.05
				local deltaTime = math_clamp((radius - horizon) * 0.1 * distanceFactor, MIN_STEP, MAX_STEP * distanceFactor)
				if radius > 30.0 then
					local farBoost = (radius - 30.0) * 0.08
					deltaTime = math_max(deltaTime, MIN_STEP + farBoost)
					deltaTime = math_min(deltaTime, MAX_STEP * 2.5)
				end
				local sphereProximity = math_abs(radius - photonSphere)
				deltaTime = math_min(deltaTime, MIN_STEP + sphereProximity * 0.15)
				local horizonRefinement = smoothstep(0.2, 0.0, math_abs(positionY))
				local currentDelta = deltaTime * (1.0 - horizonRefinement * 0.7)

				local accelX = 0.0
				local accelY = 0.0
				local accelZ = 0.0
				local omega = 0.0
				if enableLensing then
					accelX, accelY, accelZ, omega = kerrAcceleration(
						positionX,
						positionY,
						positionZ,
						velocityX,
						velocityY,
						velocityZ,
						mass,
						spinA,
						frameDraggingStrength
					)
					accelX *= lensingStrength
					accelY *= lensingStrength
					accelZ *= lensingStrength
					local zamoAngle = omega * currentDelta
					velocityX, velocityZ = rotatePair(velocityX, velocityZ, math_sin(zamoAngle), math_cos(zamoAngle))
				end

				local halfDeltaSquared = 0.5 * currentDelta * currentDelta
				positionX += velocityX * currentDelta + accelX * halfDeltaSquared
				positionY += velocityY * currentDelta + accelY * halfDeltaSquared
				positionZ += velocityZ * currentDelta + accelZ * halfDeltaSquared
				local newRadius = math_sqrt(positionX * positionX + positionY * positionY + positionZ * positionZ)

				if enableLensing and accumAlpha < 0.95 then
					local newAccelX, newAccelY, newAccelZ = kerrAcceleration(
						positionX,
						positionY,
						positionZ,
						velocityX,
						velocityY,
						velocityZ,
						mass,
						spinA,
						frameDraggingStrength
					)
					newAccelX *= lensingStrength
					newAccelY *= lensingStrength
					newAccelZ *= lensingStrength
					local correction = 0.5 * currentDelta
					velocityX += (accelX + newAccelX) * correction
					velocityY += (accelY + newAccelY) * correction
					velocityZ += (accelZ + newAccelZ) * correction
				end
				velocityX, velocityY, velocityZ = normalize3(velocityX, velocityY, velocityZ)

				if previousYForCrossings * positionY < 0.0 and newRadius < photonSphere * 2.0 and newRadius > horizon then
					photonCrossings = math_min(photonCrossings + 1, 3)
				end

				if showRedshift then
					local potential = math_sqrt(math_max(0.0, 1.0 - schwarzschildRadius / newRadius))
					if redshiftInitialized then
						maxRedshift = math_min(maxRedshift, potential)
					else
						maxRedshift = potential
						redshiftInitialized = true
					end
				end
				previousYForCrossings = positionY

				if enableDisk and not showRedshift then
					accumR, accumG, accumB, accumAlpha = sampleAccretionDisk(
						noiseBuffer,
						positionX,
						positionY,
						positionZ,
						previousX,
						previousY,
						previousZ,
						velocityX,
						velocityY,
						velocityZ,
						isco,
						mass,
						spinA,
						spinNormalized,
						diskOuter,
						diskScaleHeight,
						diskTemperature,
						diskDensity,
						currentDelta,
						timeSeconds,
						enableDoppler,
						accumR,
						accumG,
						accumB,
						accumAlpha
					)
					if accumAlpha > 0.99 then
						break
					end
				end

				if enableJets then
					accumR, accumG, accumB, accumAlpha = sampleJets(
						noiseBuffer,
						positionX,
						positionY,
						positionZ,
						velocityX,
						velocityY,
						velocityZ,
						horizon,
						deltaTime,
						timeSeconds,
						accumR,
						accumG,
						accumB,
						accumAlpha
					)
				end
			end

			if enableRedshift and showRedshift then
				local value = if hitHorizon then 0.0 else maxRedshift
				local redT = smoothstep(0.0, 0.3, value)
				local yellowT = smoothstep(0.3, 0.7, value)
				local blueT = smoothstep(0.7, 1.0, value)
				local heatR = redT
				local heatG = 0.0
				local heatB = 0.0
				heatR += (1.0 - heatR) * yellowT
				heatG += (1.0 - heatG) * yellowT
				heatB += (0.0 - heatB) * yellowT
				heatR += (0.0 - heatR) * blueT
				heatG += (0.0 - heatG) * blueT
				heatB += (1.0 - heatB) * blueT
				writeRGBA(output, outputOffset, heatR, heatG, heatB)
				continue
			end

			local backgroundR = 0.0
			local backgroundG = 0.0
			local backgroundB = 0.0
			if enableStars then
				backgroundR, backgroundG, backgroundB = starfield(noiseBuffer, velocityX, velocityY, velocityZ, timeSeconds)
			end

			local photonR = 0.0
			local photonG = 0.0
			local photonB = 0.0
			if enablePhotonGlow and not hitHorizon then
				local finalRadius = math_sqrt(positionX * positionX + positionY * positionY + positionZ * positionZ)
				local distanceToRing = math_abs(finalRadius - photonSphere)
				local directRing = math_exp(-distanceToRing * 40.0) * 1.8 * lensingStrength
				local higherOrderRing = 0.0
				if photonCrossings > 0 then
					local sharpness = 60.0 + photonCrossings * 30.0
					local brightness = math_exp(-photonCrossings) * 1.2
					higherOrderRing = math_exp(-distanceToRing * sharpness) * brightness * lensingStrength
				end
				local ringValue = directRing + higherOrderRing
				photonR = ringValue
				photonG = ringValue
				photonB = ringValue
			end

			local ergoR = 0.0
			local ergoG = 0.0
			local ergoB = 0.0
			if absoluteSpin > 0.1 and not hitHorizon then
				local finalRadius = math_sqrt(positionX * positionX + positionY * positionY + positionZ * positionZ)
				local cosTheta = positionY / math_max(finalRadius, 0.001)
				local ergosphere = kerrErgosphere(mass, spinA, cosTheta)
				local glow = math_exp(-math_abs(finalRadius - ergosphere) * 20.0) * 0.35 * absoluteSpin
				ergoR = 0.3 * glow
				ergoG = 0.35 * glow
				ergoB = 0.9 * glow
			end

			if hitHorizon then
				backgroundR = 0.0
				backgroundG = 0.0
				backgroundB = 0.0
			end

			local remainingAlpha = 1.0 - accumAlpha
			local finalR = backgroundR * remainingAlpha + accumR + photonR * remainingAlpha + ergoR * remainingAlpha
			local finalG = backgroundG * remainingAlpha + accumG + photonG * remainingAlpha + ergoG * remainingAlpha
			local finalB = backgroundB * remainingAlpha + accumB + photonB * remainingAlpha + ergoB * remainingAlpha

			if showKerrShadow then
				local camDirectionX, camDirectionY, camDirectionZ = normalize3(rayOriginX, rayOriginY, rayOriginZ)
				local skyRightX = camDirectionZ
				local skyRightY = 0.0
				local skyRightZ = -camDirectionX
				skyRightX, skyRightY, skyRightZ = normalize3(skyRightX, skyRightY, skyRightZ)
				local skyUpX = camDirectionY * skyRightZ - camDirectionZ * skyRightY
				local skyUpY = camDirectionZ * skyRightX - camDirectionX * skyRightZ
				local skyUpZ = camDirectionX * skyRightY - camDirectionY * skyRightX

				local impactCrossX = camDirectionY * rayDirectionZ - camDirectionZ * rayDirectionY
				local impactCrossY = camDirectionZ * rayDirectionX - camDirectionX * rayDirectionZ
				local impactCrossZ = camDirectionX * rayDirectionY - camDirectionY * rayDirectionX
				local originMagnitude = math_sqrt(rayOriginX * rayOriginX + rayOriginY * rayOriginY + rayOriginZ * rayOriginZ)
				impactCrossX *= originMagnitude
				impactCrossY *= originMagnitude
				impactCrossZ *= originMagnitude

				local alpha = -(impactCrossX * skyUpX + impactCrossY * skyUpY + impactCrossZ * skyUpZ)
				local beta = impactCrossX * skyRightX + impactCrossY * skyRightY + impactCrossZ * skyRightZ
				local distance = shadowGuideDistance(shadowCurve, alpha, beta, SHADOW_POINT_COUNT)
				local thickness = mass * 0.045
				if distance < thickness then
					local edge = smoothstep(thickness, thickness * 0.5, distance)
					finalR += (0.0 - finalR) * edge
					finalG += (1.0 - finalG) * edge
					finalB += (0.0 - finalB) * edge
				end
			end

			if polarizationEnabled then
				finalR += (polarizationR - finalR) * polarizationMix
				finalG += (polarizationG - finalG) * polarizationMix
				finalB += (polarizationB - finalB) * polarizationMix
			end

			if plungeEnvelopeScale > 0.0 then
				local plungeBrightness = 1.0 + 0.05 * plungeEnvelopeScale
				finalR *= plungeBrightness
				finalG *= plungeBrightness
				finalB *= plungeBrightness
			end

			finalR = math_pow(math_max(acesChannel(finalR), 0.0), 0.4545)
			finalG = math_pow(math_max(acesChannel(finalG), 0.0), 0.4545)
			finalB = math_pow(math_max(acesChannel(finalB), 0.0), 0.4545)
			writeRGBA(output, outputOffset, finalR, finalG, finalB)
		end
	end
end

function BlackHoleRenderer.CreateShadowCurve(settings: Settings): buffer
	local shadowCurve = buffer_create(SHADOW_POINT_COUNT * 8)
	local radius = 3.0 * math_sqrt(3.0) * settings.mass
	for index = 0, SHADOW_POINT_COUNT - 1 do
		local angle = index / SHADOW_POINT_COUNT * TAU
		local offset = index * 8
		buffer_writef32(shadowCurve, offset, math_cos(angle) * radius * (1.0 + 0.08 * settings.spin))
		buffer_writef32(shadowCurve, offset + 4, math_sin(angle) * radius * (1.0 - 0.05 * math_abs(settings.spin)))
	end
	return shadowCurve
end

function BlackHoleRenderer.RenderTileIntoBuffer(
	output: buffer,
	outputStridePixels: number,
	absoluteWidth: number,
	absoluteHeight: number,
	startX: number,
	startY: number,
	endX: number,
	endY: number,
	destinationX: number,
	destinationY: number,
	timeSeconds: number,
	settings: Settings,
	shadowCurve: buffer
): ()
	-- Render into an existing buffer.
	renderKernel(
		output,
		outputStridePixels,
		absoluteWidth,
		absoluteHeight,
		startX,
		startY,
		endX,
		endY,
		destinationX,
		destinationY,
		timeSeconds,
		settings,
		SHARED_NOISE,
		SHARED_BLUE_NOISE,
		shadowCurve
	)
end

function BlackHoleRenderer.DefaultSettings(): Settings
	return {
		mass = 1.0,
		spin = 0.88,
		diskDensity = 3.2,
		diskTemperature = 14000.0,
		zoom = 30.0,
		lensingStrength = 0.82,
		frameDraggingStrength = 1.15,
		diskSize = 50.0,
		diskScaleHeight = 0.12,
		maxRaySteps = 320,

		cameraOrbitX = 0.5,
		cameraOrbitY = 0.5,
		cameraPositionX = 0.0,
		cameraPositionY = 0.0,
		cameraPositionZ = 0.0,
		cameraQuaternionX = 0.0,
		cameraQuaternionY = 0.0,
		cameraQuaternionZ = 0.0,
		cameraQuaternionW = 1.0,

		showRedshift = false,
		showKerrShadow = false,
		debugUV = false,
		lowQuality = false,

		enableLensing = true,
		enableDisk = true,
		enableDoppler = true,
		enableStars = true,
		enablePhotonGlow = true,
		enableJets = true,
		enableRedshift = true,

		polarizationEnabled = false,
		stokesIntensity = 1.0,
		stokesQ = 0.0,
		stokesU = 0.0,
		stokesV = 0.0,
		plungeEnvelopeScale = 0.25,
	}
end

function BlackHoleRenderer.new(width: number, height: number): BlackHoleRenderer
	assert(width > 0 and height > 0, "EditableImage dimensions must be positive")
	width = math_floor(width)
	height = math_floor(height)
	local editableImage = AssetService:CreateEditableImage({
		Size = Vector2.new(width, height),
	})
	assert(editableImage, "AssetService:CreateEditableImage() failed")

	local self = setmetatable({
		Width = width,
		Height = height,
		Pixels = buffer_create(width * height * 4),
		Image = editableImage,
		Noise = SHARED_NOISE,
		BlueNoise = SHARED_BLUE_NOISE,
		ShadowCurve = buffer_create(SHADOW_POINT_COUNT * 8),
		Origin = Vector2.new(0, 0),
		ImageSize = Vector2.new(width, height),
		PreparedMass = -1.0,
		PreparedSpin = -2.0,
	}, BlackHoleRenderer)
	return self :: any
end

function BlackHoleRenderer.Prepare(self: BlackHoleRenderer, settings: Settings): ()
	if self.PreparedMass == settings.mass and self.PreparedSpin == settings.spin then
		return
	end
	local radius = 3.0 * math_sqrt(3.0) * settings.mass
	for index = 0, SHADOW_POINT_COUNT - 1 do
		local angle = index / SHADOW_POINT_COUNT * TAU
		local pointX = math_cos(angle) * radius * (1.0 + 0.08 * settings.spin)
		local pointY = math_sin(angle) * radius * (1.0 - 0.05 * math_abs(settings.spin))
		local offset = index * 8
		buffer_writef32(self.ShadowCurve, offset, pointX)
		buffer_writef32(self.ShadowCurve, offset + 4, pointY)
	end
	self.PreparedMass = settings.mass
	self.PreparedSpin = settings.spin
end

function BlackHoleRenderer.Clear(self: BlackHoleRenderer, red: number?, green: number?, blue: number?, alpha: number?): ()
	local redByte = math_floor(saturate(red or 0.0) * 255.0 + 0.5)
	local greenByte = math_floor(saturate(green or 0.0) * 255.0 + 0.5)
	local blueByte = math_floor(saturate(blue or 0.0) * 255.0 + 0.5)
	local alphaByte = math_floor(saturate(alpha or 1.0) * 255.0 + 0.5)
	local pixels = self.Pixels
	local imageWidth = self.Width
	local imageHeight = self.Height
	local byteLength = imageWidth * imageHeight * 4
	for offset = 0, byteLength - 4, 4 do
		buffer_writeu8(pixels, offset, redByte)
		buffer_writeu8(pixels, offset + 1, greenByte)
		buffer_writeu8(pixels, offset + 2, blueByte)
		buffer_writeu8(pixels, offset + 3, alphaByte)
	end
end

function BlackHoleRenderer.RenderTile(
	self: BlackHoleRenderer,
	startX: number,
	startY: number,
	endX: number,
	endY: number,
	timeSeconds: number,
	settings: Settings
): ()
	self:Prepare(settings)
	startX = math_clamp(math_floor(startX), 0, self.Width)
	startY = math_clamp(math_floor(startY), 0, self.Height)
	endX = math_clamp(math_floor(endX), startX, self.Width)
	endY = math_clamp(math_floor(endY), startY, self.Height)
	renderKernel(
		self.Pixels,
		self.Width,
		self.Width,
		self.Height,
		startX,
		startY,
		endX,
		endY,
		startX,
		startY,
		timeSeconds,
		settings,
		self.Noise,
		self.BlueNoise,
		self.ShadowCurve
	)
end

function BlackHoleRenderer.RenderFull(self: BlackHoleRenderer, timeSeconds: number, settings: Settings): ()
	self:RenderTile(0, 0, self.Width, self.Height, timeSeconds, settings)
end

function BlackHoleRenderer.Upload(self: BlackHoleRenderer): ()
	self.Image:WritePixelsBuffer(self.Origin, self.ImageSize, self.Pixels)
end

function BlackHoleRenderer.UploadRegion(self: BlackHoleRenderer, startX: number, startY: number, width: number, height: number, compactPixels: buffer): ()
	self.Image:WritePixelsBuffer(Vector2.new(startX, startY), Vector2.new(width, height), compactPixels)
end

function BlackHoleRenderer.CopyCompactTile(self: BlackHoleRenderer, startX: number, startY: number, width: number, height: number, compactPixels: buffer): ()
	local pixels = self.Pixels
	local imageWidth = self.Width
	local rowByteLength = width * 4
	for row = 0, height - 1 do
		local sourceOffset = row * rowByteLength
		local destinationRow = startY + row
		local destinationPixel = destinationRow * imageWidth + startX
		local destinationOffset = destinationPixel * 4
		buffer_copy(pixels, destinationOffset, compactPixels, sourceOffset, rowByteLength)
	end
end

function BlackHoleRenderer.RenderDetachedTile(
	absoluteWidth: number,
	absoluteHeight: number,
	startX: number,
	startY: number,
	endX: number,
	endY: number,
	timeSeconds: number,
	settings: Settings
): buffer
	-- Render a separate tile buffer.
	local tileWidth = endX - startX
	local tileHeight = endY - startY
	local tilePixels = buffer_create(tileWidth * tileHeight * 4)
	local shadowCurve = BlackHoleRenderer.CreateShadowCurve(settings)
	BlackHoleRenderer.RenderTileIntoBuffer(
		tilePixels,
		tileWidth,
		absoluteWidth,
		absoluteHeight,
		startX,
		startY,
		endX,
		endY,
		0,
		0,
		timeSeconds,
		settings,
		shadowCurve
	)
	return tilePixels
end

function BlackHoleRenderer.Destroy(self: BlackHoleRenderer): ()
	self.Image:Destroy()
end

-- Extra physics helpers.
BlackHoleRenderer.Physics = {
	IsShadowEllipse = isShadowEllipse,
	KerrRadius = kerrRadius,
	KerrHorizon = kerrHorizon,
	KerrISCO = kerrISCO,
	KerrPhotonSphere = kerrPhotonSphere,
	KerrPhotonSphereRetro = kerrPhotonSphereRetro,
	KerrShadowRadius = kerrShadowRadius,
	KerrErgosphere = kerrErgosphere,
	AdaptiveFbm = adaptiveFractalNoise,
	Blackbody = blackbody,
}

return BlackHoleRenderer

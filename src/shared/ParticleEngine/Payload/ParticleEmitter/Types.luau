--!strict

export type EmissionDirection = "Top" | "Bottom" | "Left" | "Right"
export type Loops = "RenderStepped" | "Stepped" | "Heartbeat"

export type ParticleFrame = {
	position: UDim2,
	size: number,
	transparency: number,
	color: Color3,
	rotation: number,
	rectSize: Vector2?,
	rectOffset: Vector2?,
}

export type ParticleEmitter = {
	Color: ColorSequence | Color3,
	Size: NumberSequence | number,
	Texture: string,
	Transparency: NumberSequence | number,
	ZOffset: NumberRange | number,

	Parent: GuiBase2d?,

	EmissionDirection: EmissionDirection,
	Enabled: boolean,
	Lifetime: NumberRange | number,
	Rate: number,
	Rotation: NumberRange | number,
	RotSpeed: NumberRange | number,
	Speed: NumberRange | number,
	SpreadAngle: number,

	Acceleration: Vector2,
	TimeScale: number,
	AspectRatio: number,

	FlipbookLayout: Enum.ParticleFlipbookLayout?,
	FlipbookFramerate: NumberRange?,
	FlipbookStartRandom: boolean?,
	SpriteResolution: number?,

	_parentSize: Vector2,
	_particles: { Particle },
	_connection: RBXScriptConnection?,
	_random: Random,
	_emitQueue: number,
	_parentSizeConnection: RBXScriptConnection?,

	Emit: (self: ParticleEmitter, particleCount: number?) -> (),
	GetAliveCount: (self: ParticleEmitter) -> number,
	RefreshParentSize: (self: ParticleEmitter) -> (),
	Destroy: (self: ParticleEmitter) -> (),
}

export type Particle = {
	Color: ColorSequence | Color3,
	Size: NumberSequence | number,
	Texture: string,
	Transparency: NumberSequence | number,
	ZOffset: number,

	EmissionDirection: EmissionDirection,
	Lifetime: number,
	Rotation: number,
	RotSpeed: number,
	Speed: number,
	SpreadAngle: number,

	Acceleration: Vector2,
	AspectRatio: number,

	FlipbookLayout: Enum.ParticleFlipbookLayout?,
	FlipbookFramerate: number?,
	FlipbookStartRandom: boolean?,
	SpriteResolution: number?,

	_particleEmitter: ParticleEmitter,
	_started: number,
	_position: UDim2,
	_label: ImageLabel,
	_displayRotation: number,
	_currentAcceleration: Vector2,
	_currentFrame: number,
	_flipbookTimer: number,
	_pendingFrame: ParticleFrame?,

	Compute: (self: Particle, dt: number) -> ParticleFrame,
	Apply: (self: Particle) -> (),
	Destroy: (self: Particle) -> (),
}

return nil

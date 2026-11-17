--!strict

local HyperText = require(game.ReplicatedStorage.HyperText.Main)

local container = script.Parent
local animationFrame = script:WaitForChild("Animation")

local markups = HyperText.newMarkups()
markups.color.value = Color3.new(0, 0, 0)
markups.size.value = 40
markups.horizontalAlignment.value = Enum.HorizontalAlignment.Left
markups.verticalAlignment.value = Enum.VerticalAlignment.Center

local text = "The quick brown fox jumps over the lazy dog"

local animations : {[string] : {string}} = {
	slide = {
		"<anim=slide dur=.2 dir=down offset=.9 rot=75><trans=0 tweenDur=.15>%s</trans></anim>",
		"<anim=slide dur=.2 dir=down offset=1 rot=720><trans=0 tweenDur=.35>%s</trans></anim>",
		"<anim=slide dur=.2 dir=up offset=1.4 rot=-240>%s</anim>",
	},
	bounce = {
		"<anim=bounce dur=.75 dir=down offset=1.1><trans=0 tweenDur=.2>%s</trans></anim>",
		"<anim=bounce dur=.42 dir=down offset=.5><trans=0 tweenDur=.4>%s</trans></anim>",
		"<anim=bounce dur=1.1 dir=up offset=1.8>%s</anim>",
	},
	transparent = {
		"<anim=/><trans=0 tweenDur=.8>%s</trans></anim>",
		"<anim=/><trans=0 tweenFrom=.6 tweenDur=1.3>%s</trans></anim>",
		"<anim=/><trans=0 tweenDur=5>%s</trans></anim>",
	},
	wiggle = {
		"<anim=wiggle dur=.2><trans=0 tweenDur=.2>%s</trans></anim>",
		"<anim=wiggle dur=1.8 freq=.75 offset=.12 amp=.12>%s</anim>",
		"<anim=wiggle dur=.9 freq=3 offset=.05 amp=.06><trans=0 tweenDur=.15>%s</trans></anim>",
	},
	grow = {
		"<anim=grow><trans=0 tweenDur=.25>%s</trans></anim>",
		"<anim=grow dur=1.25 startScale=.25 exp=2>%s</anim>",
		"<anim=grow dur=1.4 startScale=2 exp=.75><trans=0 tweenDur=.25>%s</trans></anim>",
	},
}

for name, variants in pairs(animations) do
	local frame = animationFrame:Clone()
	frame.Parent = script.Parent
	
	markups.size.value = frame.NameContainer.AbsoluteSize.Y
	local obj = HyperText.new(frame.NameContainer, markups)
	obj:Render(name)
	
	local containers = frame.Variants:QueryDescendants("Frame") :: {Frame}
	
	for i, variant in ipairs(variants) do
		local container = containers[i]
		
		markups.size.value = container.AbsoluteSize.Y
		local obj = HyperText.new(container, markups)
		
		task.spawn(function()
			while true do
				obj:Render(string.format(variant, text))

				task.wait(3)
			end
		end)
	end	
end

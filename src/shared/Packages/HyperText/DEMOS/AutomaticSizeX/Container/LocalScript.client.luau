local HyperText = require(game.ReplicatedStorage.HyperText.Main)
local TweenService = game:GetService("TweenService")

local container = script.Parent

local markups = HyperText.newMarkups()
markups.font.value = "rbxasset://fonts/families/JosefinSans.json"
markups.weight.value = Enum.FontWeight.Bold
markups.size.value = container.AbsoluteSize.Y
markups.interval.value = .02
markups.anim.value = HyperText.DELETE
markups.trans.attributes.tweenDur = .125

-- required to get automatic size for the x axis on the container to work
markups.sizeConstraint.value = Enum.SizeConstraint.RelativeYY
markups.scaleDimension.value = "Y"

local demoText = "This text renders inside a container with AutomaticSize set to X"

local obj = HyperText.new(container, markups)

while true do
	obj:Clear()
	obj:Render(demoText, true, false)

	task.wait(5)
end
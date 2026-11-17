local HyperText = require(game.ReplicatedStorage.HyperText.Main)
local TweenService = game:GetService("TweenService")

local container = script.Parent

local markups = HyperText.newMarkups()
markups.font.value = "rbxasset://fonts/families/JosefinSans.json"
markups.weight.value = Enum.FontWeight.Bold
markups.size.value = container.AbsoluteSize.X * .125
markups.interval.value = .02
markups.anim.value = HyperText.DELETE
markups.trans.attributes.tweenDur = .125

-- required to get automatic size for the y axis on the container to work
markups.sizeConstraint.value = Enum.SizeConstraint.RelativeXX
markups.scaleDimension.value = "X"

local demoText = "This module allows for containers to have AutomaticSize set to either X or Y by using the sizeConstraint and scaleDimension markup"

local obj = HyperText.new(container, markups)

while true do
	obj:Clear()
	obj:Render(demoText, true)
	
	task.wait(5)
end
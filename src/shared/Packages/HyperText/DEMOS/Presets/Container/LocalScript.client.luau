--!strict

local HyperText = require(game.ReplicatedStorage.HyperText.Main)

local container = script.Parent

local function getSize() : number
	return container.AbsoluteSize.X * .03
end

local defaultMarkups = HyperText.newMarkups()
defaultMarkups.horizontalAlignment.value = Enum.HorizontalAlignment.Left
defaultMarkups.verticalAlignment.value = Enum.VerticalAlignment.Center
defaultMarkups.sizeConstraint.value = Enum.SizeConstraint.RelativeXX
defaultMarkups.size.value = getSize()

local markups = {
	BurnBright = "<interval=0>"
		.. "<font=rbxasset://fonts/families/FredokaOne.json><weight=Regular>"
		.. "<anim=wiggle dur=1.8 loop=true offset=.08 amp=.075 rot=true><trans=0 tweenDur=.3>"
		.. "<gradient=true colors=124,9,3;255,48,12;255,153,25;255,246,164 rot=90 moveDir=left moveSpeed=.16 spacing=.24>"
		.. "<stroke=true color=64,5,2 thickness=.035 trans=.02>"
		.. "<fog=true color=255,91,21 rate=.18 chance=45 lifetime=1.4,2.2 velX=-.04,.04 velY=-.12,-.05 accelX=-.03,.03 accelY=-.08,-.03 startTrans=.76,.88 endTrans=1,1 startSize=.28,.45 endSize=1.2,1.8 startPosX=-.3,.3 startPosY=.1,.35>"
		.. "BURN BRIGHT"
		.. "</fog></stroke></gradient></trans></anim></weight></font></interval>",
	
	DoNotFollow = "<interval=0>"
		.. "<font=rbxasset://fonts/families/RobotoMono.json><weight=Bold>"
		.. "<anim=wiggle dur=3.2 loop=true offset=.2 amp=.045 rot=true><trans=0 tweenDur=.3>"
		.. "<shake=true loop=true maxOffset=.007 maxRot=1.5>"
		.. "<gradient=true colors=8,48,27;52,255,125;226,255,237;52,255,125;8,48,27 rot=0 moveDir=right moveSpeed=.13 spacing=.8>"
		.. "<stroke=true color=1,12,5 thickness=.035 trans=.01>"
		.. "<strokeGradient=true colors=2,34,13;30,188,76;188,255,210;30,188,76;2,34,13 rot=0 moveDir=left moveSpeed=.08 spacing=.24>"
		.. "<fog=true color=81,255,146 rate=.75 chance=85 lifetime=3.2,4.8 velX=-.035,.035 velY=-.065,-.02 rotVel=-24,24 accelX=-.02,.02 accelY=-.04,-.012 startTrans=.78,.9 endTrans=1,1 startSize=.5,.85 endSize=2.5,4 startPosX=-.48,.48 startPosY=-.3,.35>"
		.. "DO NOT FOLLOW"
		.. "</fog></strokeGradient></stroke></gradient></shake></trans></anim></weight></font></interval>",
	
	PressStart = "<interval=0>"
		.. "<font=rbxasset://fonts/families/PressStart2P.json><weight=Regular>"
		.. "<anim=/><trans=0 tweenFrom=.9 tweenDur=.45 loopTween=true>"
		.. "<gradient=true colors=0,238,255;255,31,190;255,235,30;0,238,255 rot=90 individual=true moveDir=right moveSpeed=.28>"
		.. "<stroke=true color=3,2,15 thickness=.035 trans=0>"
		.. "<strokeGradient=true colors=255,235,30;255,31,190;0,238,255 individual=true moveDir=left moveSpeed=.16>"
		.. "[ PRESS START ]"
		.. "</strokeGradient></stroke></gradient></trans></anim></weight></font></interval>",
	BloodOath = "<interval=0>"
		.. "<font=rbxasset://fonts/families/RomanAntique.json><weight=Bold>"
		.. "<anim=wiggle dur=5.2 loop=true offset=.12 amp=.035 rot=true><trans=0 tweenDur=.5>"
		.. "<shake=true loop=true maxOffset=.003 maxRot=2.5>"
		.. "<gradient=true colors=38,0,5;116,0,15;227,8,30;255,89,103;227,8,30;81,0,11 rot=90 moveDir=left moveSpeed=.075 spacing=.34>"
		.. "<stroke=true color=7,0,2 thickness=.035 trans=.01>"
		.. "<strokeGradient=true colors=12,0,3;104,0,17;255,29,49;104,0,17 rot=90 moveDir=right moveSpeed=.045 spacing=.3>"
		.. "<fog=true color=183,5,27 rate=.28 chance=65 lifetime=4,6 velX=-.025,.025 velY=-.035,-.008 rotVel=-18,18 startTrans=.83,.93 endTrans=1,1 startSize=.45,.8 endSize=2.5,4 startPosX=-.45,.45 startPosY=-.25,.35>"
		.. "BLOOD OATH"
		.. "</fog></strokeGradient></stroke></gradient></shake></trans></anim></weight></font></interval>",
	CallOfTheDeep = "<interval=0>"
		.. "<font=rbxasset://fonts/families/Balthazar.json><weight=Regular>"
		.. "<anim=wiggle dur=2.1 loop=true offset=.06 amp=.035 rot=true><trans=0 tweenDur=.35>"
		.. "<gradient=true colors=1,10,28;3,47,99;0,136,184;87,232,255;205,249,255;3,47,99 rot=90 moveDir=left moveSpeed=.09 spacing=.55>"
		.. "<stroke=true color=0,8,24 thickness=.035 trans=.03>"
		.. "<strokeGradient=true colors=0,18,53;0,122,174;108,240,255;0,18,53 rot=90 moveDir=right moveSpeed=.06 spacing=.5>"
		.. "<fog=true color=22,143,177 rate=.12 chance=45 lifetime=4,6 velX=-.02,.02 velY=-.035,-.012 rotVel=-15,15 accelY=-.015,-.005 startTrans=.9,.96 endTrans=1,1 startSize=.6,1 endSize=3,4 startPosX=-.45,.45 startPosY=-.2,.3>"
		.. "CALL OF THE DEEP"
		.. "</fog></strokeGradient></stroke></gradient></trans></anim></weight></font></interval>",
	StayFrosty = "<interval=0>"
		.. "<font=rbxasset://fonts/families/JosefinSans.json><weight=Bold>"
		.. "<anim=/><trans=0 tweenDur=.75>"
		.. "<gradient=true colors=22,73,156;77,214,255;246,253,255;143,178,255 rot=90 individual=true moveDir=right moveSpeed=.12>"
		.. "<stroke=true thickness=.035 trans=.08>"
		.. "<strokeGradient=true colors=241,255,255;90,219,255;24,75,173 rot=-90 individual=true moveDir=left moveSpeed=.08>"
		.. "<shiny=true color=218,250,255 rate=.26 chance=45 lifetime=1.5,2.3 accelY=-.08,-.03 startTrans=.05,.2 endTrans=1,1 startSize=.24,.38 endSize=.05,.12 startPosX=-.4,.4 startPosY=-.35,.35 startRot=-30,30>"
		.. "STAY FROSTY"
		.. "</shiny></strokeGradient></stroke></gradient></trans></anim></weight></font></interval>",
	CoreMeltdown = "<interval=0>"
		.. "<font=rbxasset://fonts/families/GothamSSm.json><weight=Heavy>"
		.. "<anim=wiggle dur=1 loop=true offset=.15 amp=.065 rot=true><trans=0 tweenDur=.3>"
		.. "<shake=true loop=true maxOffset=.012 maxRot=6>"
		.. "<gradient=true colors=12,68,12;88,255,28;236,255,43;249,255,220 rot=-25 individual=true moveDir=right moveSpeed=.28>"
		.. "<stroke=true color=3,24,3 thickness=.035 trans=.02>"
		.. "<strokeGradient=true colors=243,255,72;78,255,31;5,72,16 rot=25 individual=true moveDir=left moveSpeed=.18>"
		.. "CORE MELTDOWN"
		.. "</strokeGradient></stroke></gradient></shake></trans></anim></weight></font></interval>",
	GoldenLegacy = "<interval=0>"
		.. "<font=rbxasset://fonts/families/AccanthisADFStd.json><weight=Bold>"
		.. "<anim=/><trans=0 tweenDur=.9>"
		.. "<gradient=true colors=72,43,6;151,104,28;222,174,69;255,225,143;255,255,244;225,178,72;104,65,10 rot=10 moveDir=right moveSpeed=.035 spacing=.16>"
		.. "<stroke=true color=35,20,2 thickness=.035 trans=.02>"
		.. "<strokeGradient=true colors=62,34,3;180,126,34;255,225,135;255,252,220;137,87,15 rot=10 moveDir=left moveSpeed=.02 spacing=.18>"
		.. "<shiny=true color=255,232,157 rate=.8 chance=85 lifetime=1.5,2.4 rotVel=-15,15 startTrans=0,.12 endTrans=1,1 startSize=.18,.32 endSize=.035,.09 startPosX=-.48,.48 startPosY=-.45,.42 startRot=-35,35>"
		.. "GOLDEN LEGACY"
		.. "</shiny></strokeGradient></stroke></gradient></trans></anim></weight></font></interval>",
	HighVoltage = "<interval=0>"
		.. "<font=rbxasset://fonts/families/Zekton.json><weight=Bold>"
		.. "<anim=wiggle dur=.55 loop=true offset=.18 amp=.035 rot=true><trans=0 tweenDur=.2>"
		.. "<shake=true loop=true maxOffset=.018 maxRot=8>"
		.. "<gradient=true colors=255,235,33;255,255,245;64,238,255;21,84,255 individual=true rot=-20 moveDir=right moveSpeed=.45>"
		.. "<stroke=true color=3,8,19 thickness=.035 trans=.01>"
		.. "<strokeGradient=true colors=255,246,80;52,231,255;36,74,255 individual=true rot=20 moveDir=left moveSpeed=.3>"
		.. "<shiny=true color=255,244,113 rate=.35 chance=55 lifetime=.5,1 velX=-.08,.08 velY=-.1,.02 rotVel=-90,90 accelY=-.08,-.02 startTrans=0,.15 endTrans=1,1 startSize=.18,.35 endSize=.03,.08 startPosX=-.45,.45 startPosY=-.4,.4>"
		.. "HIGH VOLTAGE"
		.. "</shiny></strokeGradient></stroke></gradient></shake></trans></anim></weight></font></interval>",
	NightDrive = "<interval=0><anim=/>"
		.. "<font=rbxasset://fonts/families/Zekton.json><weight=Bold><italic=true>"
		.. "<gradient=true colors=92,22,150;202,25,255;255,45,160;255,126,42;47,229,255;44,89,220 rot=-15 spacing=.25>"
		.. "<stroke=true color=8,2,22 thickness=.035 trans=.02>"
		.. "<strokeGradient=true colors=255,51,180;69,235,255;255,255,255;202,25,255 rot=-15 spacing=.32>"
		.. "<underline=true>"
		.. "NIGHT DRIVE"
		.. "</underline></strokeGradient></stroke></gradient></italic></weight></font></anim></interval>",
	CipherCracked = "<interval=.055>"
		.. "<font=rbxasset://fonts/families/Inconsolata.json><weight=Bold>"
		.. "<shake=true dur=.62 maxOffset=.055 maxRot=90>"
		.. "<decode=true dur=.5 freq=15>"
		.. "<anim=slide dur=.5 dir=down offset=0 rot=50000><trans=0 tweenDur=.25>"
		.. "<gradient=true colors=111,118,125;177,185,192;126,133,140 rot=90 spacing=.45>"
		.. "<stroke=true thickness=.035 trans=.18>"
		.. "<strokeGradient=true colors=42,47,52;98,105,112;49,54,60 rot=90 spacing=.5>"
		.. "CYPHER"
		.. "</strokeGradient></stroke></gradient>"
		.. " <wait=.5>"
		.. "<gradient=true colors=4,73,31;17,169,69;91,255,143;238,255,243;31,209,97 rot=12 moveDir=right moveSpeed=.07 spacing=.18>"
		.. "<stroke=true thickness=.035 trans=.02>"
		.. "<strokeGradient=true colors=1,37,14;11,119,45;79,241,126;3,70,25 rot=-12 moveDir=left moveSpeed=.04 spacing=.22>"
		.. "<shiny=true color=199,255,218 rate=1.1 chance=90 lifetime=.8,1.4 velX=-.02,.02 velY=-.05,-.015 rotVel=-25,25 accelY=-.04,-.01 startTrans=0,.15 endTrans=1,1 startSize=.15,.28 endSize=.025,.07 startPosX=-.46,.46 startPosY=-.4,.4 startRot=-25,25>"
		.. "CRACKED"
		.. "</shiny></strokeGradient></stroke></gradient></trans></anim>"
		.. "</shake></weight></font></interval></decode>",
	MakeAWish = "<interval=.09>"
		.. "<font=rbxasset://fonts/families/Balthazar.json><weight=Regular><italic=true>"
		.. "<stroke=true color=10,6,32 thickness=.035 trans=.03>"
		.. "<anim=/><trans=0 tweenDur=.8>"
		.. "<gradient=true colors=52,34,132;116,103,255;190,221,255;255,255,255 rot=-18 moveDir=right moveSpeed=.055 spacing=.18>"
		.. "<strokeGradient=true colors=31,18,91;119,104,255;221,242,255 rot=18 moveDir=left moveSpeed=.035 spacing=.2>"
		.. "<shiny=true color=199,225,255 rate=.45 chance=80 lifetime=1.2,2.1 velX=-.025,.025 velY=-.06,-.015 rotVel=-35,35 startTrans=.05,.2 endTrans=1,1 startSize=.15,.28 endSize=.025,.07 startPosX=-.45,.45 startPosY=-.4,.4>"
		.. "MAKE <wait=.16>A"
		.. "</shiny></strokeGradient></gradient></trans></anim>"
		.. "<wait=.3>"
		.. "<anim=/><trans=0 tweenDur=1.05>"
		.. "<gradient=true colors=130,76,12;239,180,62;255,244,171;255,255,255;255,218,105 rot=15 moveDir=left moveSpeed=.08 spacing=.1>"
		.. "<strokeGradient=true colors=92,49,7;255,201,72;255,255,230 rot=-15 moveDir=right moveSpeed=.05 spacing=.14>"
		.. "<shiny=true color=255,239,157 rate=1.8 chance=100 lifetime=1.3,2.3 velX=-.035,.035 velY=-.075,-.018 rotVel=-50,50 startTrans=0,.12 endTrans=1,1 startSize=.18,.34 endSize=.03,.08 startPosX=-.48,.48 startPosY=-.45,.4>"
		.. " WISH"
		.. "</shiny></strokeGradient></gradient></trans></anim>"
		.. "</stroke></italic></weight></font></interval>",
	ImpactWarning = "<interval=.045>"
		.. "<font=rbxasset://fonts/families/GothamSSm.json><weight=Heavy>"
		.. "<anim=bounce dur=.2 dir=down offset=.7><trans=0 tweenDur=.1>"
		.. "<shake=true dur=.35 maxOffset=.07 maxRot=12>"
		.. "<gradient=true colors=117,5,2;255,39,8;255,162,28;255,244,171 rot=90 moveDir=left moveSpeed=.16 spacing=.2>"
		.. "<stroke=true color=45,2,0 thickness=.035 trans=.01>"
		.. "IMPACT <wait=.15>INCOMING"
		.. "</stroke></gradient></shake></trans></anim></weight></font></interval>",
	QuestionablePlan = "<interval=.038>"
		.. "<font=rbxasset://fonts/families/PressStart2P.json><weight=Regular>"
		.. "<stroke=true color=35,37,40 thickness=.035 trans=0>"
		.. "<strokeGradient=true colors=244,244,244;78,81,84;28,29,32 rot=90 individual=true>"
		.. "<gradient=true colors=255,255,255;190,194,196;247,247,247 rot=90 individual=true>"
		.. "<anim=grow dur=.5><trans=0 tweenDur=.08>"
		.. "You call "
		.. "</gradient>"
		.. "<gradient=true colors=255,248,184;255,190,39;232,103,15 rot=90 individual=true>"
		.. "THAT"
		.. "</gradient>"
		.. "<gradient=true colors=255,255,255;190,194,196;247,247,247 rot=90 individual=true>"
		.. " a plan?"
		.. "</trans></anim></gradient>"
		.. "</strokeGradient></stroke></weight></font></interval>",
	RainbowRush = "<interval=.035>"
		.. "<font=rbxasset://fonts/families/FredokaOne.json><weight=Regular>"
		.. "<anim=wiggle dur=.5 freq=3 offset=.14 amp=.22 rot=true><trans=0 tweenDur=.1>"
		.. "<rainbow=true freq=.18 offset=.07>"
		.. "<stroke=true color=13,4,26 thickness=.035 trans=.01>"
		.. "<shiny=true color=255,255,255 rate=.25 chance=50 lifetime=.8,1.4 startTrans=0,.15 endTrans=1,1 startSize=.2,.38 endSize=.04,.1 startPosX=-.4,.4 startPosY=-.4,.4>"
		.. "RAINBOW <wait=.12>RUSH!"
		.. "</shiny></stroke></rainbow></trans></anim></weight></font></interval>",
}

local markupOrder : {keyof<typeof(markups)>} = {
	"BurnBright",
	"DoNotFollow",
	"PressStart",
	"BloodOath",
	"CallOfTheDeep",
	"StayFrosty",
	"CoreMeltdown",
	"GoldenLegacy",
	"HighVoltage",
	"NightDrive",
	"CipherCracked",
	"MakeAWish",
	"ImpactWarning",
	"QuestionablePlan",
	"RainbowRush",
}

local containers : {GuiObject} = {}

for _, v in ipairs(container:GetChildren()) do
	if v:IsA("Frame") then
		for _, v in ipairs(v:GetChildren()) do
			if v:IsA("Frame") then
				table.insert(containers, v)
			end
		end
	end
end

for index, name in markupOrder do
	local container = containers[index]
	local markup = markups[name]
	local obj = HyperText.new(container, defaultMarkups)
	
	defaultMarkups.size.value = getSize()
	
	obj:UpdateDefaultMarkups(defaultMarkups)
	obj:Render(markup, true, false, true)
	
	local size = obj:GetConstructionSize()
	
	if size then
		container.Size = UDim2.fromScale(
			math.min(size.X / (container.Parent :: Frame).AbsoluteSize.X, 1),
			container.Size.Y.Scale
		)

		if index > 10 then
			task.spawn(function()
				while true do
					defaultMarkups.size.value = getSize()
					
					obj:UpdateDefaultMarkups(defaultMarkups)
					obj:Render(markup, true)

					task.wait(2)
				end
			end)
		else
			defaultMarkups.size.value = getSize()
			
			obj:UpdateDefaultMarkups(defaultMarkups)
			obj:Render(markup)
		end
	end
end

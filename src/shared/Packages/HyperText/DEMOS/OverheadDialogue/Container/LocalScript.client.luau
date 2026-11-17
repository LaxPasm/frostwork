--!strict

local TweenService = game:GetService("TweenService")
local RunService = game:GetService("RunService")

local HyperText = require(game.ReplicatedStorage.HyperText.Main)
local signal = require(game.ReplicatedStorage.HyperText.Signal)

local screenGui = script.Parent.Parent
local dialogueContainer = script.Parent
local dialogue = dialogueContainer:WaitForChild("Dialogue")
local bottom = dialogue:WaitForChild("Bottom")
local continueImage = bottom:WaitForChild("Continue")
local container = dialogue:WaitForChild("Container")

local DIALOGUE_TEXT_SIZE = 24
local DIALOGUE_RESIZE_DUR = .5
local DIALOGUE_TWEEN_ALPHA_EXPONENT = 4

local TYPEWRITER_SOUND_ID = 82721741115142
local CONTINUE_SOUND_ID = 92647604633081

local CONTINUE_IMAGE_TWEEN_DUR = .5
local CONTINUE_IMAGE_TWEEN_OFFSET = .25

local markups = HyperText.newMarkups()
markups.anim.value = "slide"
markups.anim.attributes.dur = .1
markups.anim.valueAttributes.slide.dir = "down"
markups.anim.valueAttributes.slide.offset = .4
markups.anim.valueAttributes.slide.rot = 20
markups.soundId.value = TYPEWRITER_SOUND_ID
markups.font.value = "rbxasset://fonts/families/JosefinSans.json"
markups.weight.value = Enum.FontWeight.SemiBold
markups.size.value = DIALOGUE_TEXT_SIZE
markups.color.value = Color3.fromRGB(50, 50, 50)
markups.soundId.attributes.volume = 2
markups.trans.attributes.tweenDur = .35
markups.shake.attributes.loop = true
markups.scaleDimension.value = "X"

local RAINBOW_TEXT = "<rainbow=true freq=.35 offset=.08><anim=wiggle rot=true dur=1 loop=true amp=.18 freq=1.2>%s</anim></rainbow>"
local KRAWL_MARKUP = "<weight=ExtraBold><color=red><shake=true>Krawl</weight></color></shake>"
local DIALOGUES = {
	"Click here for a short dialogue example.",
	"The " .. KRAWL_MARKUP .. " struck at night when I was already asleep.",
	"But a big commotion woke me up.<wait=.7> When I peeked out the window,<wait=.7> the village square was already teaming with " .. KRAWL_MARKUP .. ".",
	"Then I heard chief " .. string.format(RAINBOW_TEXT, "Radese") .. " shouting for us to flee to the <color=darkorange>Sanctum Ruins</color>.<wait=.7> It's all a blur after that.",
	"I've never been so <italic=true>frightened</italic> in my entire life."
}

local hyperTextObj = HyperText.new(container, markups)

local defaultContinueImagePos = continueImage.Position
local dialogueOffset = dialogue.AbsoluteSize.Y - container.AbsoluteSize.Y

local lastHeight = container.AbsoluteSize.Y
local dialogueIndex = 1
local dialogueTweenCon : RBXScriptConnection?
local onRenderEndedCon : signal.connectionClassType<boolean?>?
local dialogueTweenConTargetSize : UDim2?
local renderThread : thread?

local continueSound = Instance.new("Sound", script)
continueSound.SoundId = "rbxassetid://" .. CONTINUE_SOUND_ID

local function resizeDialogueUi(height : number)
	local newDialogueHeight = height + dialogueOffset
	
	container.Size = UDim2.fromScale(container.Size.X.Scale, height / newDialogueHeight)
	
	if lastHeight ~= height then
		lastHeight = height
		
		local startTime = os.clock()
		local startSize = dialogue.Size
		local tagetSize = UDim2.fromScale(dialogue.Size.X.Scale, newDialogueHeight / dialogueContainer.AbsoluteSize.Y)
		dialogueTweenConTargetSize = tagetSize
		
		local con : RBXScriptConnection
		con = RunService.RenderStepped:Connect(function(dt)
			local t = math.clamp((os.clock() - startTime) / DIALOGUE_RESIZE_DUR, 0, 1)

			local alpha = TweenService:GetValue(t, Enum.EasingStyle.Back, Enum.EasingDirection.Out)
			dialogue.Size = startSize:Lerp(tagetSize, alpha ^ DIALOGUE_TWEEN_ALPHA_EXPONENT)

			if t == 1 and con.Connected then
				con:Disconnect()
			end
		end)
		dialogueTweenCon = con
		
		task.wait(DIALOGUE_RESIZE_DUR)
	end
end

local function toggleContinueVisibility(visible : boolean)	
	if visible then
		continueImage.Position = defaultContinueImagePos
		
		TweenService:Create(
			continueImage,
			TweenInfo.new(CONTINUE_IMAGE_TWEEN_DUR, Enum.EasingStyle.Quad, Enum.EasingDirection.InOut, -1, true),
			{
				Position = UDim2.fromScale(
					continueImage.Position.X.Scale,
					defaultContinueImagePos.Y.Scale + CONTINUE_IMAGE_TWEEN_OFFSET
				)
			}
		):Play()
		
		continueImage.Visible = true
	else
		continueImage.Visible = false
	end
end

local function onClick()
	if not hyperTextObj.rendering then
		if renderThread then
			task.cancel(renderThread)
		end
		
		if onRenderEndedCon then
			onRenderEndedCon:Disconnect()
		end
				
		if dialogueTweenCon and dialogueTweenCon.Connected and dialogueTweenConTargetSize then
			dialogueTweenCon:Disconnect()
			
			dialogue.Size = dialogueTweenConTargetSize
		end
		
		renderThread = task.spawn(function()
			toggleContinueVisibility(false)

			if continueSound.IsPlaying then
				continueSound:Stop()
			end
			
			continueSound:Play()
			
			local index = dialogueIndex
			
			-- constructing the render's layout without visually rendering anything
			hyperTextObj:Render(DIALOGUES[index], true, true, true)

			local size = hyperTextObj:GetConstructionSize()
			
			if size then
				local height = size.Y
				
				resizeDialogueUi(height)

				-- toggling the continue image when completed
				onRenderEndedCon = hyperTextObj.onRenderEnded:Once(function()
					toggleContinueVisibility(true)
				end)

				-- the visual render
				hyperTextObj:Render(DIALOGUES[index])
			end
		end)
		
		dialogueIndex = dialogueIndex % #DIALOGUES + 1
	else
		-- complete render if still rendering
		hyperTextObj:CompleteRender()
		
		toggleContinueVisibility(true)
	end
end

task.wait(3)

onClick()

dialogue.MouseButton1Up:Connect(onClick)

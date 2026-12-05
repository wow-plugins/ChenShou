-- 双击头像打标记 QuickMark
-- 双击目标头像，在旁边弹出 3×3 的队伍标记面板：8 个图标加一个取消，顺序和系统
-- 右键菜单一致，点一下就标上，不用再进二级菜单。
--
-- 原理（务必理解后再改动）：
--   - 头像只是 TargetFrame 上的一张贴图，鼠标点击全落在 TargetFrame 这个按钮上。
--     这里在它的 OnClick 后面挂钩子，自己计时判定双击；不拦截点击，原有的左键右键照常。
--   - 9 个格子是安全按钮，走客户端自带的 raidtarget 安全动作，行为和系统菜单一致：
--     目标已有同一个图标时再点会取消，权限规则也一样。
--     不能用宏：宏里的 /run SetRaidTarget 在这个客户端会被拦，弹 ForceTaint_Strong
--    （2026-12-05 实测，暴雪有意限制）。打标记是受保护的操作，只有这种安全路径能执行。
--   - 格子直接挂在弹窗上：滚动子框架里的安全按钮在这个客户端点不动（江湖录实测）。
--   - 弹窗里装着安全按钮，客户端因此不许它贴到贴图或文字上，连“贴在贴图上的框架”
--     也不能贴（实测 2026-12-05，两种都报 Cannot anchor protected frames to regions）。
--     所以弹窗只贴目标框架本身，上下与框架居中（头像就在框架上下居中的位置）。
--     排版（位置、缩放）只在脱战时更新：这类框架战斗中改锚点会被拦。
--   - 加密值：GetRaidTargetIndex（目标当前是哪个标记）返回的是加密值，而且无条件；
--     UnitGUID 对敌对目标也是。插件代码不许拿加密值做比较、做判断、做运算，做了立刻
--     报错，客户端默认还不显示这种报错（2026-12-05 实测：目标有了标记后面板就弹不出来，
--     连错两轮才定位到这里）。所以这里不读“当前标记”，也不画金底——目标头像上
--     本来就有系统画的当前标记；编号只存着，比较前先用 issecretvalue 问能不能比。
--     交给客户端调的回调一律先用 ChenShou.Guard 包一层，出错会打到聊天栏。

local ORDER = { 8, 7, 6, 5, 4, 3, 2, 1, 0 }; -- 格子顺序同系统菜单：骷髅→星星，0 = 取消
local ICONS = "Interface\\TargetingFrame\\UI-RaidTargetingIcons";
local CLEAR_ICON = "Interface\\Buttons\\UI-GroupLoot-Pass-Up"; -- 取消：掷骰面板上"放弃"用的红叉

local POPUP_NAME = "ChenShouQuickMarkPopup"; -- Esc 收起要靠全局名（UISpecialFrames 按名字找）

local CELL = 34;   -- 格子边长
local GAP = 4;     -- 格子间距
local PADDING = 6; -- 弹窗内边距，也是弹窗离目标框架的距离

local DOUBLE_CLICK_SECONDS = 0.4; -- 两次点击间隔不超过它算双击
local LEAVE_SECONDS = 0.25;       -- 鼠标离开目标框架和面板超过这么久就收起
local NEAR_PAD = 6;               -- 判定"鼠标还在附近"时向外放宽的边距

local feature = { title = "双击头像打标记" };
local active = false; -- 关掉功能后钩子还在，但什么都不做
local lastClick;      -- 上一次点中头像的时刻，用来和下一次配成双击
local targetGUID;     -- 弹窗打开时目标的编号；可能是加密值，只存着（见 SameTarget）
local popup;          -- 标记面板
local portrait;       -- 头像贴图

------------------------------------------------------------------------
-- 弹窗
------------------------------------------------------------------------

-- 光标是否落在 region（框架或贴图）的矩形里，向外放宽 pad。
-- GetCursorPosition 和 GetLeft 差一个有效缩放，scale 传 region 所属框架的 GetEffectiveScale()
local function MouseIn(region, scale, pad, x, y)
	x, y = x / scale, y / scale;
	local left, bottom = region:GetLeft(), region:GetBottom();
	return left ~= nil
		and x >= left - pad and x <= left + region:GetWidth() + pad
		and y >= bottom - pad and y <= bottom + region:GetHeight() + pad;
end

-- 目标还是弹窗打开时的那个吗。
-- 目标的编号可能是加密值（敌对目标就是），插件代码不许拿它做比较：先用 issecretvalue
-- 问能不能比，比不了就当没换，由“鼠标离开就收起”那条规则收起。
-- 编号只放在普通变量里：放到框架对象上，客户端可能把整个框架的坐标都当成加密值
-- issecretvalue 是客户端自带的函数；万一客户端没有，下面按能比处理
local function SameTarget(guid, opened)
	if issecretvalue and (issecretvalue(guid) or issecretvalue(opened)) then
		return true;
	end
	return guid == opened;
end

-- 弹窗贴在目标框架旁边，上下与框架居中；onRight 为假时翻到框架左边。
-- 两边都只贴目标框架本身：带安全按钮的弹窗不能贴贴图，也不能贴“贴在贴图上的框架”
--（两种都在游戏里实测报过 Cannot anchor protected frames to regions）
local function AnchorPopup(onRight)
	popup:ClearAllPoints();
	if onRight then
		popup:SetPoint("LEFT", TargetFrame, "RIGHT", PADDING, 0);
	else
		popup:SetPoint("RIGHT", TargetFrame, "LEFT", -PADDING, 0);
	end
	popup:SetPoint("TOP", TargetFrame, "TOP", 0, (popup:GetHeight() - TargetFrame:GetHeight()) / 2);
end

-- 弹窗和目标框架同缩放；目标框架在编辑模式里挪过位置，所以每次弹出都重新放。
-- 右边放不下（贴到屏幕边）就翻到左边
local function PlacePopup()
	local eff = TargetFrame:GetEffectiveScale() / UIParent:GetEffectiveScale();
	local right = TargetFrame:GetRight() * eff;
	AnchorPopup(right + (PADDING + popup:GetWidth()) * eff <= UIParent:GetRight());
	popup:SetScale(eff);
end

local function CreatePopup()
	local side = PADDING * 2 + CELL * 3 + GAP * 2;
	popup = CreateFrame("Frame", POPUP_NAME, UIParent, "BackdropTemplate");
	popup:SetSize(side, side);
	popup:SetClampedToScreen(true);
	popup:SetFrameStrata("DIALOG");
	popup:SetBackdrop({
		bgFile = "Interface\\Buttons\\WHITE8x8",
		edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
		tile = false, tileSize = 8, edgeSize = 12,
		insets = { left = 3, right = 3, top = 3, bottom = 3 },
	});
	popup:SetBackdropColor(0, 0, 0, 0.75);
	popup:Hide();

	local cells = {}; -- [格序] = 按钮，格序对应 ORDER
	for i, index in ipairs(ORDER) do
		local row, col = math.floor((i - 1) / 3), (i - 1) % 3;
		local cell = CreateFrame("Button", nil, popup, "SecureActionButtonTemplate");
		cell:SetSize(CELL, CELL);
		cell:SetPoint("TOPLEFT", popup, "TOPLEFT",
			PADDING + col * (CELL + GAP), -(PADDING + row * (CELL + GAP)));
		cell:SetAttribute("type", "raidtarget");
		if index > 0 then
			cell:SetAttribute("marker", index); -- action 缺省为 toggle：已有同一图标时再点会取消
		else
			cell:SetAttribute("action", "clear");
		end
		cell:RegisterForClicks("AnyDown", "AnyUp"); -- 按下/抬起都注册：兼容“按下施法”开或关，只会触发一次
		-- 抬起时才收。开了“按下施法”时按下那一刻动作已经执行；没开时动作要等抬起才执行，
		-- 点下就收走的话抬起时按钮已经不在鼠标底下了，动作不会执行
		cell:SetScript("PostClick", ChenShou.Guard(feature, function(_, _, down)
			if not down then
				popup:Hide();
				GameTooltip:Hide();
			end
		end));

		local icon = cell:CreateTexture(nil, "ARTWORK");
		icon:SetSize(26, 26);
		icon:SetPoint("CENTER");
		if index > 0 then
			icon:SetTexture(ICONS);
			SetRaidTargetIconTexture(icon, index); -- 目标框架上的标记图标就是这个函数切的
		else
			icon:SetTexture(CLEAR_ICON);
		end

		local highlight = cell:CreateTexture(nil, "HIGHLIGHT");
		highlight:SetTexture("Interface\\Buttons\\WHITE8x8");
		highlight:SetVertexColor(1, 1, 1, 0.20);
		highlight:SetAllPoints(true);

		local text = index > 0 and _G["RAID_TARGET_" .. index] or RAID_TARGET_NONE;
		cell:SetScript("OnEnter", ChenShou.Guard(feature, function(cell)
			GameTooltip:SetOwner(cell, "ANCHOR_TOP");
			GameTooltip:SetText(text);
			GameTooltip:Show();
		end));
		cell:SetScript("OnLeave", ChenShou.Guard(feature, function() GameTooltip:Hide() end));

		cells[i] = cell;
	end
	popup.cells = cells;

	function popup:Open()
		if not InCombatLockdown() then
			PlacePopup(); -- 战斗中不动布局，沿用上一次的
		end
		targetGUID = UnitGUID("target"); -- 可能是加密值：只存着，用的时候见 SameTarget
		self.away = 0;
		self:Show();
	end

	popup:SetScript("OnUpdate", ChenShou.Guard(feature, function(self, elapsed)
		-- 目标没了（目标框架自己收起）或换了就收起：面板是给刚才那个目标弹的，留着容易标错人
		if not TargetFrame:IsShown() or not SameTarget(UnitGUID("target"), targetGUID) then
			self:Hide();
			return;
		end

		-- 鼠标离开目标框架和面板一会儿就收起
		local x, y = GetCursorPosition();
		if MouseIn(popup, popup:GetEffectiveScale(), NEAR_PAD, x, y)
			or MouseIn(TargetFrame, TargetFrame:GetEffectiveScale(), NEAR_PAD, x, y) then
			self.away = 0;
		else
			self.away = self.away + elapsed;
			if self.away >= LEAVE_SECONDS then
				self:Hide();
			end
		end
	end));
end

------------------------------------------------------------------------
-- 双击判定
------------------------------------------------------------------------

-- 给 TargetFrame.OnClick 挂的钩子
local OnTargetClick = ChenShou.Guard(feature, function(_, button, down)
	if not active or button ~= "LeftButton" or down or IsModifierKeyDown() then
		return; -- 右键、按下、带修饰键的点击另有含义，不掺和
	end

	local x, y = GetCursorPosition();
	if not MouseIn(portrait, TargetFrame:GetEffectiveScale(), 0, x, y) then
		lastClick = nil; -- 点在头像以外的位置，重新计数
		return;
	end

	local now = GetTime();
	if lastClick and now - lastClick <= DOUBLE_CLICK_SECONDS then
		lastClick = nil;
		if popup:IsShown() then
			popup:Hide(); -- 再双击一次收起
		else
			popup:Open();
		end
		return;
	end
	lastClick = now;
end);

------------------------------------------------------------------------
-- 功能登记
------------------------------------------------------------------------

function feature:Init()
	portrait = TargetFrame.TargetFrameContainer and TargetFrame.TargetFrameContainer.Portrait;
	if not portrait then
		error("找不到 TargetFrame.TargetFrameContainer.Portrait，客户端的目标框架结构变了");
	end

	CreatePopup();
	AnchorPopup(true); -- 先按常见情况挂在右边；放不放得下等弹出时再按实际位置判断
	UISpecialFrames[#UISpecialFrames + 1] = POPUP_NAME;
	TargetFrame:HookScript("OnClick", OnTargetClick);
end

function feature:Enable()
	active = true;
end

function feature:Disable()
	active = false;
	lastClick = nil;
	popup:Hide();
end

ChenShou:RegisterFeature("QuickMark", feature);

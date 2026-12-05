-- 趁手 ChenShou
-- 保留系统界面，只把用着不顺手的地方调顺手。
-- 每项功能是一个 Lua 文件，向这里登记；加功能 = 加文件，不用改这里。
-- /chenshou 列出全部功能，/chenshou 功能名 开关某一项。

local ADDON_NAME = "ChenShou";

ChenShou = {}; -- 全局命名空间，功能文件通过它登记

local PREFIX       = "|cff7fff7f[趁手]|r ";
local ERROR_PREFIX = "|cffff2020[趁手]|r ";

-- ChenShouDB 是插件存盘的唯一数据（SavedVariables，退出或 /reload 时由客户端写进 WTF 目录）：
--   off = { [功能名] = true }   关掉的功能；没写在这里的功能一律开启，新加的功能默认生效
local db;
local features = {}; -- 按登记顺序：{ key, title, Init, Enable, Disable, initialized }

------------------------------------------------------------------------
-- 功能登记
------------------------------------------------------------------------

-- 登记一项功能。def 的字段：
--   title               聊天栏里显示的名字
--   Init()              第一次开启时调用一次：建界面、挂钩子
--   Enable / Disable()  可选，每次开 / 关时调用
function ChenShou:RegisterFeature(key, def)
	def.key = key;
	features[#features + 1] = def;
end

function ChenShou:IsEnabled(key)
	return not (db and db.off[key]);
end

-- 把一项功能的函数包一层：调用出错时把错误和位置打到聊天栏，返回是否成功（不吞错误）。
-- 交给客户端去调的回调（点击、每帧刷新）也必须先包这一层：客户端默认不显示 Lua 报错，
-- 运行中的错不自己报出来就完全看不见，查起来只能靠猜
function ChenShou.Guard(feature, func)
	return function(...)
		local args = { ... };
		local ok, err = xpcall(function() func(unpack(args)) end, function(e)
			return tostring(e) .. "  位置：" .. debugstack(2, 3, 0);
		end);
		if not ok then
			print(ERROR_PREFIX .. "功能「" .. feature.title .. "」出错：" .. err);
		end
		return ok;
	end
end

-- 调一项功能的函数（Init / Enable / Disable），self 传功能自己
local function Call(feature, func)
	return ChenShou.Guard(feature, func)(feature);
end

local function SetEnabled(feature, enabled)
	if not enabled then
		db.off[feature.key] = true;
		if feature.initialized and feature.Disable then
			Call(feature, feature.Disable);
		end
		return;
	end

	db.off[feature.key] = nil;
	if not feature.initialized then
		-- 先记下再初始化：中途出错时，已经建了一半的界面和钩子不会再被建第二遍
		feature.initialized = true;
		if not Call(feature, feature.Init) then
			return;
		end
	end
	if feature.Enable then
		Call(feature, feature.Enable);
	end
end

------------------------------------------------------------------------
-- 事件与命令
------------------------------------------------------------------------

local eventFrame = CreateFrame("Frame");
eventFrame:RegisterEvent("ADDON_LOADED");
eventFrame:SetScript("OnEvent", function(_, event, arg1)
	if event == "ADDON_LOADED" and arg1 == ADDON_NAME then
		ChenShouDB = ChenShouDB or { off = {} };
		db = ChenShouDB;
		for _, feature in ipairs(features) do
			if ChenShou:IsEnabled(feature.key) then
				SetEnabled(feature, true);
			end
		end
	end
end);

SLASH_CHENSHOU1 = "/chenshou";
SlashCmdList["CHENSHOU"] = function(msg)
	local key = strtrim(msg or "");
	if key == "" then
		for i, feature in ipairs(features) do
			print(PREFIX .. ("%d. %s（%s）— %s"):format(i, feature.title, feature.key,
				ChenShou:IsEnabled(feature.key) and "开启" or "关闭"));
		end
		print(PREFIX .. "开关某一项：/chenshou 功能名");
		return;
	end

	local wanted = strlower(key);
	for _, feature in ipairs(features) do
		if strlower(feature.key) == wanted then
			local enabled = not ChenShou:IsEnabled(feature.key);
			-- 首次开启要建界面、给暴雪的框架挂钩子，这些战斗中做不了
			if enabled and not feature.initialized and InCombatLockdown() then
				print(ERROR_PREFIX .. ("战斗中没法开启「%s」，脱战后再试。"):format(feature.title));
				return;
			end
			SetEnabled(feature, enabled);
			print(PREFIX .. ("「%s」已%s。"):format(feature.title, enabled and "开启" or "关闭"));
			return;
		end
	end
	print(ERROR_PREFIX .. ("没有叫 %s 的功能。"):format(key));
end;

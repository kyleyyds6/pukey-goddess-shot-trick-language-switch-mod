-- 运行时反射校准常量（基于 UE 5.8 + UE4SS v4.0.0 实机 UE4SS.log 采集结果固化）
-- 禁止在此文件硬编码具体语言顺序或索引映射；语言列表在运行时从 SupportedLanguages 动态枚举。

local constants = {}

constants.MOD_NAME = "PukeyLanguageSwitch"

-- 1. 用户设置与语言子系统（Bacchus）
constants.CLASSES = {
    USER_SETTINGS_SUBSYSTEM = "BCS_UserSettingsSubsystem",
    USER_SETTINGS_SUBSYSTEM_PATH = "/Script/Bacchus.BCS_UserSettingsSubsystem",

    GAME_USER_SETTINGS = "BCS_GameUserSettings",
    GAME_USER_SETTINGS_PATH = "/Script/Bacchus.BCS_GameUserSettings",

    DEV_USER_SETTINGS_CDO = "/Script/Bacchus.Default__BCS_DeveloperSettings_UserSettings",
    DEV_USER_SETTINGS_CLASS = "BCS_DeveloperSettings_UserSettings",

    LOCALIZED_TEXT_SUBSYSTEM = "BCS_LocalizedTextSubsystem",
    LOCALIZED_TEXT_SUBSYSTEM_PATH = "/Script/Bacchus.BCS_LocalizedTextSubsystem",

    DIALOGUE_SUBSYSTEM = "BCS_DialogueSubsystem",
    DIALOGUE_SUBSYSTEM_PATH = "/Script/Bacchus.BCS_DialogueSubsystem",

    DIALOGUE_TEXT_WIDGET = "BCS_DialogueTextWidget",
    MAIN_GAME_DIALOGUE_TEXT_CLASS = "/Game/Bacchus/Art/UI/MainGame/WB_MainGame_DialogueText.WB_MainGame_DialogueText_C",

    CHOICE_LIST_WIDGET = "BCS_ChoiceListWidget",
    HAND_CHOICE_WIDGET = "BCS_HandChoiceWidget",
    WB_CHOISE_CLASS = "/Game/Bacchus/Art/UI/Choice/WB_Choise.WB_Choise_C",
    CHOBI_WAIT_CHOICE = "BCS_ChobiCommand_WaitChoice",

    SETTING_MENU_WIDGET = "BCS_SettingMenuWidget",
    WB_SETTING_CLASS = "/Game/Bacchus/Art/UI/Setting/WB_Setting.WB_Setting_C",
    SETTING_VIEW_MODEL = "BCS_ViewModel_Setting",
    SETTING_CHOICE_BUTTON = "BCS_SettingChoiceButton",
    WB_SETTING_CHOICE_BUTTON_LANG_CLASS = "/Game/Bacchus/Art/UI/Setting/WB_Setting_ChoiceButtonLang.WB_Setting_ChoiceButtonLang_C",
    WB_SETTING_OPTION_ROW_CLASS = "/Game/Bacchus/Art/UI/Setting/WB_Setting_OptionRow.WB_Setting_OptionRow_C",

    KISMET_INTL_CDO = "/Script/Engine.Default__KismetInternationalizationLibrary",
    KISMET_TEXT_CDO = "/Script/Engine.Default__KismetTextLibrary",
    WIDGET_BP_LIB_CDO = "/Script/UMG.Default__WidgetBlueprintLibrary",
    USER_WIDGET_PATH = "/Script/UMG.UserWidget",
    PLAYER_CONTROLLER_CLASS = "PlayerController",
}

-- 2. 枚举常量（实机反射与二进制枚举表校准）
constants.ENUMS = {
    SETTING_TAB = {
        BASIC = 0,
        SOUND = 1,
        LANGUAGE = 2,
    },
    SETTING_ITEM = {
        QUALITY = 0,
        WINDOW_MODE = 1,
        RESOLUTION = 2,
        FRAME_RATE = 3,
        TEXT_SPEED = 4,
        VOLUME_MASTER = 5,
        VOLUME_BGM = 6,
        VOLUME_SE = 7,
        VOLUME_VOICE = 8,
        LANGUAGE = 9,
        LOOK_SENSITIVITY = 10,
        LOOK_INVERT = 11,
        KEYBOARD_LAYOUT = 12,
        SPECIAL_SCREEN_EFFECT = 13,
        SEARCH_FOV = 14,
        SEARCH_MOVE_SPEED = 15,
    },
    UI_NAVIGATION = {
        LEFT = 0,
        RIGHT = 1,
        UP = 2,
        DOWN = 3,
        NEXT = 4,
        PREVIOUS = 5,
    },
}

-- 3. 反射函数全名（用于 RegisterHook）
constants.HOOKS = {
    -- 语言设置
    SET_LANGUAGE_BY_INDEX = "/Script/Bacchus.BCS_UserSettingsSubsystem:SetLanguageByIndex",
    GET_LOCALIZED_TEXT = "/Script/Bacchus.BCS_LocalizedTextSubsystem:GetLocalizedText",

    -- 对话子系统与对话文本控件
    CHANGE_CURRENT_DIALOGUE_TEXT = "/Script/Bacchus.BCS_DialogueSubsystem:ChangeCurrentDialogueText",
    CHANGE_CURRENT_DIALOGUE_TEXT_FOR_REQUEST = "/Script/Bacchus.BCS_DialogueSubsystem:ChangeCurrentDialogueTextForRequest",
    CHANGE_CURRENT_DIALOGUE_FOR_REQUEST = "/Script/Bacchus.BCS_DialogueSubsystem:ChangeCurrentDialogueForRequest",
    NOTIFY_DIALOGUE_TEXT_REVEALED = "/Script/Bacchus.BCS_DialogueSubsystem:NotifyDialogueTextRevealed",
    BROADCAST_FINISH_DIALOGUE_ANIM = "/Script/Bacchus.BCS_DialogueSubsystem:BroadcastFinishDialogueTextAnimation",
    BROADCAST_FINISH_DIALOGUE_ANIM_FOR_REQ = "/Script/Bacchus.BCS_DialogueSubsystem:BroadcastFinishDialogueTextAnimationForRequest",
    HANDLE_DIALOGUE_REQUEST = "/Script/Bacchus.BCS_DialogueTextWidget:HandleDialogueRequest",
    SHOW_CHOICE_DIALOGUE_TEXT = "/Script/Bacchus.BCS_InteractObjectReward:ShowChoiceDialogueText",
    CHOICE_LIST_SET_CHOICES = "/Script/Bacchus.BCS_ChoiceListWidget:SetChoices",
    WB_CHOISE_SET_CHOICES = "/Game/Bacchus/Art/UI/Choice/WB_Choise.WB_Choise_C:ChobiSetChoices",

    -- 设置界面与导航
    SETTING_MENU_DECIDE = "/Script/Bacchus.BCS_SettingMenuWidget:Decide",
    SETTING_VM_COMMIT = "/Script/Bacchus.BCS_ViewModel_Setting:Commit",
    SETTING_VM_SET_SELECTED_INDEX = "/Script/Bacchus.BCS_ViewModel_Setting:SetSelectedIndex",
    UINAV_ON_SELECT = "/Script/UINavigation.UINavWidget:OnSelect",
    UINAV_ON_CHANGED_SECTION = "/Script/UINavigation.UINavWidget:OnChangedSection",
    UINAV_ON_NAVIGATE = "/Script/UINavigation.UINavWidget:OnNavigate",
    UINAV_COMP_ON_CLICKED = "/Script/UINavigation.UINavComponent:OnButtonClicked",
    OPEN_SETTING_MENU = "/Script/Bacchus.BCS_UserSettingsSubsystem:OpenSettingMenu",
}

-- 4. 关键属性名（严格匹配实机反射，含蓝图带空格属性名）
constants.PROPS = {
    -- BCS_DeveloperSettings_UserSettings / BCS_SettingLanguage
    SUPPORTED_LANGUAGES = "SupportedLanguages",
    CULTURE_NAME = "CultureName",
    DISPLAY_NAME = "DisplayName",
    STEAM_LANGUAGE = "SteamLanguage",

    -- WB_MainGame_DialogueText_C
    DLG_IS_SHOW = "IsShow",
    DLG_GOAL_TEXT = "Goal Text",
    DLG_GOAL_STRING = "Goal String",
    DLG_GOAL_STRING_LINE0 = "Goal String Line0",
    DLG_GOAL_STRING_LINE1 = "Goal String Line1",
    DLG_CURRENT_STRING_COUNT = "Current String Count",
    DLG_USE_2_LINE = "Use2Line",
    DLG_WIDGET_SWITCHER = "WidgetSwitcher_0",
    DLG_TEXT_1LINE = "TextBlock_1Line",
    DLG_TEXT_1LINE_SIZE = "TextBlock_1Line_Size",
    DLG_TEXT_2LINE_0 = "TextBlock_2Line_0",
    DLG_TEXT_2LINE_1 = "TextBlock_2Line_1",
    DLG_TEXT_2LINE_SIZE_0 = "TextBlock_2Line_Size_0",
    DLG_TEXT_2LINE_SIZE_1 = "TextBlock_2Line_Size_1",

    -- WB_Setting_C
    SETTING_LANG_PANEL = "LanguageButtonPanel",
    SETTING_LANG_BUTTON_CLASS = "LanguageButtonClass",
    SETTING_LANG_COLUMNS = "LanguageColumns",
    SETTING_LANG_BUTTONS = "LanguageButtons",
    SETTING_DESCRIPTION_TEXT = "DescriptionText",
    SETTING_DECIDE_BUTTON = "DecideButton",
    SETTING_BACK_BUTTON = "BackButton",
    SETTING_VIEW_MODEL = "ViewModel",
}

-- 5. 语言切换行为校准结论
-- 实机已确认：PreviewLanguage 未暴露为反射 UFunction；
-- BCS_UserSettingsSubsystem:SetLanguageByIndex(Index) 会立即更新文化与 FText，
-- 并写入 SystemData.sav，因此必须配合启动初始化阶段恢复 config.ini 中的 source_language。
constants.LANGUAGE_SWITCH = {
    HAS_REFLECTED_PREVIEW_LANGUAGE = false,
    SET_LANGUAGE_PERSISTS_TO_SAVE = true,
    STARTUP_RESTORE_RETRY_MS = 500,
    STARTUP_RESTORE_MAX_ATTEMPTS = 24,
}

-- 6. 手柄轮询周期（毫秒）
constants.INPUT = {
    GAMEPAD_POLL_INTERVAL_MS = 33,
}

return constants

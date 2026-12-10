// SPDX-License-Identifier: LGPL-3.0-or-later

// Settings: the setting definitions and their stores (global, project, model).
//
// The parts are in this folder; code outside it imports from this file.

export {
    type BrokenRelation,
    checkRelations,
    defaultCatalog,
    type FontLists,
    isRunLevel,
    type LadderMap,
    type LadderRung,
    MAX_LIST_TYPING,
    MAX_PATH_TYPING,
    modelSheets,
    multiModelSettings,
    type PartKind,
    type Relation,
    RUN_LEVEL_PREFIX,
    reasonFor,
    runLevelSettings,
    SettingDef,
    type SettingValue,
    settingNames,
    validateValue,
    visibleSheets,
} from "./definitions.js"

export {
    globalScope,
    type LoadResult,
    loadGlobal,
    loadModel,
    loadProject,
    loadScope,
    modelOverrides,
    modelScope,
    modelSettingsFile,
    modelStem,
    projectScope,
    type Scope,
    sameValue,
    scopeTitle,
    settingsFile,
    wipeInvalid,
} from "./store.js"

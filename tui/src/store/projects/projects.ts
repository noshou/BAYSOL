// SPDX-License-Identifier: GPL-3.0-or-later

// Projects: the project folders, the state of their runs and the model of each.
//
// Contents:
//   1. Run folder: status, liveness, settle
//   2. Projects
//   3. Models
//   4. Models written in the background, and the generated files

export {
    type AddResult,
    accepted,
    addModel,
    addModels,
    addModelsAsync,
    builtModels,
    deleteModel,
    deleteModelAsync,
    dropBuiltModels,
    extractGenerated,
    extractModels,
    GENERATED_DIR,
    generatedFiles,
    listModels,
    MODELS_PACK,
    modelPathProblem,
    modelsArchive,
    modelsDir,
    modelsProblem,
    packGenerated,
    topologies,
    topologyOf,
} from "./models.js"
export {
    brokenNames,
    createProject,
    damagedProjectsNotice,
    deleteProject,
    InvalidNameError,
    inProject,
    listProjects,
    lockedIn,
    ProjectGoneError,
    type ProjectRef,
    projectFile,
    projectNameProblem,
    readProject,
    readProjectNotes,
    writeProjectNotes,
} from "./project-folders.js"
export {
    assertNoLiveRun,
    CLAIM_FILE,
    hasRuns,
    isoStamp,
    livePid,
    liveRun,
    markStaleRuns,
    newestRuns,
    RunInProgressError,
    type RunStatus,
    readRunObject,
    runDirOf,
    runFileProblem,
    runIds,
    runJsonProblem,
    runStatus,
    settleRun,
    startLockName,
} from "./run-folders.js"

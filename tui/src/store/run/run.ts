// SPDX-License-Identifier: GPL-3.0-or-later

// Run: starting a run and running it.
//
// Contents:
//   1. Readiness: what a project has of what a run needs
//   2. Temperature: parsing the buffer's temperature, the start of its prompt
//   3. Claim: the run folder's name, the claim, the snapshot of the inputs, stale sweeps
//   4. Output: the tail of Julia's output that the run page shows
//   5. Session: the Julia child process of one run, its phases and the quit/kill hooks
//
// The state of the run folders on disk (status, liveness, settling) is in
// `projects/projects.ts`, the data of `open runs` in `run/logs.ts`.

export {
    archivePath,
    archivesHolding,
    archivesOf,
    isCompanionArchive,
    isPacked,
    materializeRunFile,
    materializeRunFileAsync,
    packableFiles,
    packRun,
    RUN_FILES,
    RunFileMissing,
    RunFileTooLarge,
    readRunBytes,
    readRunText,
    runExists,
    runFiles,
    warmRunWorkbooks,
} from "./archive.js"

export {
    claimRun,
    markAllStaleRuns,
    OutputTail,
    runCache,
    snapshotInputs,
    stageModels,
    unstageModels,
} from "./claim-and-output.js"

export {
    BRIEF_ERROR_WIDTH,
    briefError,
    conditionsText,
    damagedRunNotice,
    deleteRun,
    failedNote,
    firstErrorLine,
    folderSize,
    ladderClassesOf,
    ladderClassNotes,
    listOpenRuns,
    listRuns,
    type OpenModel,
    type OpenRow,
    type OpenRun,
    openRows,
    type PlotFile,
    prettyJson,
    RUN_GONE,
    type RunItem,
    type RunRow,
    readLogText,
    readRunFile,
    readStatisticsText,
    runFilePath,
    runFileSizes,
    runItems,
    runModels,
    sizeText,
} from "./logs.js"

export {
    compilePlots,
    dataRoot,
    destinationName,
    findCompiler,
    freeNames,
    latexProblem,
    type MoveKind,
    modelFiles,
    modelRoot,
    moveFiles,
    type PlotUnit,
    plotRoot,
    plotUnit,
    runFolder,
} from "./plot-files.js"

export {
    missingComponents,
    parseTemperature,
    projectReadiness,
    TEMPERATURE_LABEL,
    temperatureStart,
} from "./readiness.js"

export {
    bufferFacts,
    RestoreError,
    restoreBuffer,
    restoreErrorNote,
    restoreSettings,
    restoreUnits,
    watchBuffer,
} from "./restores.js"

export {
    bundledCommand,
    elapsedText,
    hasActiveRuns,
    isEnd,
    juliaArgs,
    juliaCommand,
    juliaLauncher,
    killAllNow,
    type Launcher,
    type LaunchSpec,
    newWarmUp,
    quitAll,
    type RunPhase,
    RunSession,
    type RunView,
    serveCommand,
    traceFlag,
} from "./session.js"

export {
    compareRunNames,
    parseRunStamp,
    runBrief,
    runDisplay,
    runStamp,
    ZONE_OVERRIDES,
    zoneLabel,
    zoneLabelWithSource,
} from "./stamp.js"

export {
    formatStatistics,
    shorten,
} from "./statistics.js"

export {
    defaultThreads,
    ROSETTA_MAX_THREADS,
    THREAD_MEMORY_BYTES,
} from "./threads.js"

export {
    closeAllWarmUps,
    openWarmUps,
    UNPACKING_NOTICE,
    unpackingNotice,
    WarmUp,
} from "./warm-up.js"

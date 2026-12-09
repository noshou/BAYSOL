// SPDX-License-Identifier: LGPL-3.0-or-later

// Data: the measured data of a project (its files, checks and table).
//
// The parts are in this folder; code outside it imports from this file.

export {
    measuredPoints,
    referenceWarning,
    sigmaWarning,
} from "./checks.js"

export {
    type DataMapping,
    type DataStatus,
    DEFAULT_ENERGY_UNIT,
    DEFAULT_UNITS,
    dataErrorNote,
    dataIsReady,
    dataJsonFile,
    dataTsvFile,
    ENERGY_PROBLEM,
    type EnergyUnit,
    energyUnitLabel,
    energyUnitsList,
    makeMapping,
    nextEnergyUnit,
    parseDataText,
    readDataInfo,
    readMapping,
    resetData,
    setEnergy,
    setEnergyUnit,
    setUnits,
    type Units,
    unitLabel,
    unitsList,
    writeData,
} from "./files.js"

export {
    DataFileError,
    type DataPoints,
    DEFAULT_PARSE_OPTIONS,
    extractCurve,
    guessColumns,
    headerModes,
    IMPORT_TUNABLES,
    type ImportTunables,
    isNoSigma,
    loadSource,
    NO_SIGMA,
    type ParseOptions,
    parseTable,
    type Role,
    resolveColumn,
    resolveColumns,
    resolveReferenceColumns,
    roleLabel,
    roles,
    rowsOf,
    type Source,
    separatorPresets,
    separatorProblem,
    sheetNames,
    suggestColumns,
    type Table,
    type TableRow,
    textSource,
} from "./table.js"

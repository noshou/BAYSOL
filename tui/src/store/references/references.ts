// SPDX-License-Identifier: LGPL-3.0-or-later

// References: the reference curves of a project and of a model.
//
// The parts are in this folder; code outside it imports from this file.

export {
    addReference,
    addReferenceAsync,
    copyReferences,
    currentReference,
    deleteReference,
    deleteReferenceAsync,
    freeStem,
    IMPORT_DATA_FIRST,
    listReferences,
    readReferenceFile,
    referenceFiles,
    referencesArchive,
    referencesDir,
    referenceText,
    referenceUnits,
    safeStem,
} from "./fits.js"

export {
    EMPTY_MODEL_REFERENCE,
    MAX_REFERENCE_TEXT,
    type ModelReference,
    modelReferencesFile,
    PROJECT_REFERENCE_KEY,
    projectReference,
    saveProjectReference,
} from "./model.js"

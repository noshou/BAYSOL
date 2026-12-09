// SPDX-License-Identifier: LGPL-3.0-or-later

// Template: the buffer templates (definitions, rows, recipes, flow, wizard).
//
// The parts are in this folder; code outside it imports from this file.

export {
    computeTemplate,
    ionicPerMM,
    type Outcome,
    offered,
    type RowSpec,
    restIonicStrength,
    SET_TEMPERATURE_C,
    templateById,
    templateLine,
    titrantChoices,
} from "./buffers.js"

export {
    type CustomDefinition,
    checkCustomDefinition,
    checkDefinition,
    checkTableDefinition,
    customToTemplate,
    type Definition,
    normalizeDefinition,
    type RowsResult,
    rowsFor,
    type TableDefinition,
    tableRowsAt,
} from "./defs.js"

export {
    type ConfirmStep,
    TemplateFlow,
    type TemplateStep,
} from "./flow.js"

export {
    definitionOf,
    kindOf,
    linkFor,
    offersTemplate,
    recipeLoad,
    recipeSave,
    templateOf,
    templateOfRows,
    templateRows,
    withTemplate,
} from "./recipes.js"

export {
    changedGroups,
    cleanRow,
    detach,
    linkOf,
    recompute,
    seedOfRows,
    setAtTemperature,
    signatures,
    soluteFromSpec,
    type TemplateLink,
} from "./rows.js"

export {
    TemplateWizard,
    type WizardOptions,
} from "./wizard.js"

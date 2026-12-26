// SPDX-License-Identifier: GPL-3.0-or-later

// Colour: the named colours, their notations and the theme file.
//
// The parts are in this folder; code outside it imports from this file.

export {
    baseName,
    type ColourIndex,
    type ColourSet,
    colourFamily,
    colourHex,
    colourIndex,
    colourInfo,
    colourKey,
    colourList,
    colourNames,
    colourOf,
    colourSets,
    colourWords,
    FAMILIES,
    type FamilyFilter,
    fold,
    isExcluded,
    juliaColourNames,
    listedName,
    looksLikeCode,
    mergeColourSets,
    namesOfCode,
    narrowColours,
    narrowInFamily,
    nextFamily,
    parseColourCode,
    splitTopLevel,
} from "./colours.js"

export {
    colourNotations,
    fromHex,
    parseColourCode as parseNotation,
    toHex,
} from "./notation.js"

export {
    readThemeName,
    themeFile,
    themeFileNotice,
    writeThemeName,
} from "./theme-file.js"

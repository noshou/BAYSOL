// SPDX-License-Identifier: LGPL-3.0-or-later

// Readiness and temperature: what a project has of what a run needs, and the temperature.

import { RUN_FLOW } from "../../core/environment.js"
import { formatNumber, type Parsed, parseNumber } from "../../core/terminal.js"
import { readConditions, readSolutes } from "../buffer.js"
import { dataIsReady, readDataInfo } from "../data/data.js"
import { listModels, type ProjectRef } from "../projects/projects.js"

// ========================================================================================
// 1. Readiness
// ========================================================================================

/**
 * What a project has of what a run needs, one flag each.
 *
 * @property models - at least one model.
 * @property buffer - a buffer with at least one solute, its pH and its temperature set
 *     (an unreadable file counts as missing; `^g` sets the temperature).
 * @property data - the measured curve is loaded (`data.tsv` and `data.json` valid) and
 *     the X-ray energy is set (there is no default).
 * @property run - everything above is there, so a run can start.
 */
export type Readiness = {
    models: boolean
    buffer: boolean
    data: boolean
    run: boolean
}

/**
 * Whether a project can run a fit, and which parts it still lacks (the project menu shows
 * `run` only when `run` is true).
 *
 * @throws never: a folder that cannot be read counts as missing parts.
 */
export function projectReadiness(project: ProjectRef): Readiness {
    const attempt = (check: () => boolean): boolean => {
        try {
            return check()
        } catch {
            return false
        }
    }
    const models = attempt(() => listModels(project.dir).length > 0)
    const buffer = attempt(
        () =>
            readSolutes(project.dir).length > 0 &&
            readConditions(project.dir)?.temperature !== undefined,
    )
    const data = attempt(() => dataIsReady(project.dir))
    return { models, buffer, data, run: models && buffer && data }
}

/**
 * The parts a project still lacks before it can run, in the order of the project menu:
 * `models`, `solutes`, `pH`, `temperature`, `data`, `energy`. Empty exactly when
 * [[projectReadiness]] says `run`; an unreadable folder lacks all.
 *
 * @param project - the project.
 * @returns the names of what is missing.
 * @throws never.
 */
export function missingComponents(project: ProjectRef): string[] {
    const attempt = <T>(read: () => T, otherwise: T): T => {
        try {
            return read()
        } catch {
            return otherwise
        }
    }
    const missing: string[] = []
    if (!attempt(() => listModels(project.dir).length > 0, false)) missing.push("models")
    if (!attempt(() => readSolutes(project.dir).length > 0, false)) missing.push("solutes")
    const conditions = attempt(() => readConditions(project.dir), undefined)
    if (conditions === undefined) missing.push("pH")
    if (conditions?.temperature === undefined) missing.push("temperature")
    const data = attempt(() => readDataInfo(project.dir), undefined)
    if (data?.kind !== "ok") missing.push("data")
    if (data?.kind !== "ok" || data.info.energy === null) missing.push("energy")
    return missing
}

// ========================================================================================
// 2. Temperature
// ========================================================================================

/** The label of the temperature prompt of the buffer (`^g`, after pH and σ). */
export const TEMPERATURE_LABEL = "temperature °C:"

/**
 * What typing a temperature comes to.
 *
 * @returns `{ value }` in °C, or `{ error }` with the message for the prompt: `a number,
 *     please`, or `from 0 to 100 °C` (the range of the asset file).
 */
export function parseTemperature(text: string): Parsed<number> {
    const { min, max } = RUN_FLOW.temperature
    const range = `from ${formatNumber(min)} to ${formatNumber(max)} °C`
    const parsed = parseNumber(text, {
        atLeast: { limit: min, message: range },
    })
    if ("error" in parsed) return parsed
    return parsed.value > max ? { error: range } : parsed
}

/**
 * The text the temperature prompt starts with: the buffer's, else the default.
 *
 * @param held - the temperature the buffer has, if any.
 * @returns the text.
 */
export const temperatureStart = (held?: number): string =>
    formatNumber(held ?? RUN_FLOW.temperature.default)

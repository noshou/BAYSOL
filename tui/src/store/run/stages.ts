// SPDX-License-Identifier: GPL-3.0-or-later

// Stages: where the scaffold chain of a run is, read from the `scaffold:` lines of Julia.

/**
 * The stages of the model that runs now.
 *
 * @property plan - the stages in order (`convert`, `relax`, `hydrogens`, `minimize`,
 *     `fit`).
 * @property current - the stage that runs.
 * @property detail - what Julia says about it, such as `frame 2 of 6 (OpenMM)`.
 */
export type Stages = {
    readonly plan: readonly string[]
    readonly current: string
    readonly detail: string
}

/**
 * The stages after one more line of output. A new model (`=== model ...`) clears them.
 *
 * @param before - the stages so far, `undefined` for a model with none.
 * @param line - the line.
 * @returns the stages now; `before` for a line that says nothing about them.
 */
export function stagesAfter(before: Stages | undefined, line: string): Stages | undefined {
    if (line.startsWith("=== model ")) return undefined
    const [, stage, detail] = /^scaffold: ([a-z]+): (.*)$/.exec(line) ?? []
    if (stage === undefined || detail === undefined) return before
    if (stage === "stages") return { plan: detail.split(" "), current: "", detail: "" }
    if (before === undefined || !before.plan.includes(stage)) return before
    return { plan: before.plan, current: stage, detail: stage === "fit" ? "" : detail }
}

/**
 * The stages as one line: `✓` done, `▸` now, `·` to come.
 *
 * @returns the line, such as `✓ convert  ▸ relax  · fit`.
 */
export function stageLine(stages: Stages): string {
    const at = stages.plan.indexOf(stages.current)
    const line = stages.plan
        .map((name, i) => `${i < at ? "✓" : i === at ? "▸" : "·"} ${name}`)
        .join("  ")
    return stages.detail === "" ? line : `${line}  ${stages.detail}`
}

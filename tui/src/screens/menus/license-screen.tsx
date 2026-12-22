// SPDX-License-Identifier: GPL-3.0-or-later

// The warranty, the conditions and the third-party licenses, opened from the main menu: the
// page of the logs, which only scrolls and closes.

import type { ReactNode } from "react"
import { appDir } from "../../core/environment.js"
import { type LicenseTopic, licenseText } from "../../core/license.js"
import { TextPager } from "../runs/runs.js"

/**
 * @param props.topic - the text to show.
 * @returns the screen.
 */
export function LicenseScreen({ topic }: { topic: LicenseTopic }): ReactNode {
    return (
        <TextPager
            design="blocky"
            brief
            title="license"
            subtitle={topic}
            corner={topic === "licenses" ? "third party" : "GPL-3.0"}
            runDir={appDir()}
            load={() => licenseText(topic)}
        />
    )
}

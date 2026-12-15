# cleanroom

The sources of the `bysl cleanroom` dev tool: it installs the shipped installer on a cold system (a WSL distribution, a Windows Sandbox, a user namespace or a macOS sandbox), runs a short fit there and uninstalls. On a Windows host without a Sandbox (`--runner`, or a GitHub runner), the runner target (`runner.jl`) installs the `.exe` on the machine itself, as a fresh user. The CI clean job runs it through `bysl ci-run --clean` on a fresh runner; `bysl pkg --defer-cleanroom` leaves it out of the build.

# Writing a workload

Part of the [scc-sandbox README](../README.md).

A workload is a script that turns its own settings into `scc-sandbox` flags. The rule that
keeps the guarantee intact: **it passes flags and never composes an argv.** A run calls
`scc-sandbox verify` with the very same flags before launching, and both go through
`lib/sandbox.sh`, so what was verified is what runs.

- **What to hide** goes in `--mask`. Building the path is the workload's job, including not
  building one from an empty component: `"$root/$name/$version"` with `$name` empty is
  `"$root//"`, which is a directory, and the mask would swallow the whole tree while the
  gate reported a clean blind. The core only refuses an empty path and `/`.
- **Extra environment** goes in `--setenv K=V`. Never a credential: it shows in `ps`.
- **Extra checks** go in a probe file, passed with `--probe`. It is a bash file sourced
  *inside* the container, in the same instance as the core's own probes, with the values
  from `--probe-env` in its environment (the real run does not get them). Three helpers:

  ```bash
  check section "my checks"                # a heading
  check ok|fail|note "label" "detail"      # one result line; every fail fails the gate
  expect "label" WANT GOT                  # ok if equal, else fail "want=.. got=.."
  ```

  A probe that prints no check at all is treated as broken, not as a pass.
- **What the run was about** goes in `--meta K=V` (a line in `run.meta`) and `--note TEXT`
  (a line in the gate header and the shell banner).

`workloads/software-test/` is the worked example.

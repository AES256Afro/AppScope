# Check profiles

Each `.yaml` file describes one app: how to find it (`match:`) and what "installed and
running correctly" means for it (`expect:` fails, `prefer:` warns). `TEMPLATE.yaml.example`
shows every check; `appscope check --keys` lists them too.

```bash
appscope config checks-dir ./checks     # use this folder (or set it by MDM)
appscope check --lint                   # validate every profile
appscope check                          # run them all: exit 0 pass, 1 fail, 2 bad profile
appscope check zoom --junit report.xml  # one profile, plus a JUnit report for CI
appscope check --init "Druva inSync" --write   # start a profile from a working install
```

The examples here (Zoom, Chrome) use those vendors' published team IDs; check the version
floors against your fleet before you rely on them.

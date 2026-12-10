# @NAME@: IP packaging settings.
# Packaging rules are defined in common/rules/IP_RULES.md.

# VLNV: <IP_VENDOR>:<IP_LIBRARY>:<IP_NAME>:<IP_VERSION>
# make package reads these four lines: one plain "set" line
# each, IP_VERSION as <major>.<minor> (digits).
set IP_VENDOR  hanaesori
set IP_LIBRARY ip
set IP_NAME    @NAME@
set IP_VERSION 1.0

# Release directory:
#   ip/hanaesori/<ver>/<IP_NAME>_v<major>_<minor>/
#   (<ver>: Vivado version with "_" for ".", e.g. 2023_1)

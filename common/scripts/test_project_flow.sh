#!/usr/bin/env bash

set -uo pipefail

# ============================================================
# RTL Workspace System Flow Regression Test
# ============================================================
# Usage: make test-project-flow
#
# Checks make bitstream, make vitis and make run of a system
# project (common/make/project.mk, common/scripts/run_xsct.sh,
# common/tcl/create_vitis.tcl, common/tcl/run_app.tcl) in a
# temporary copy of the workspace (Makefile, common/, board
# settings) with its own local/env.sh. The real workspace and
# local/env.sh are never read for sources or modified, and no
# tool of the machine runs: Vivado and xsct are stand-ins. The
# stand-ins run the Tcl scripts with tclsh, with the commands of
# the tools replaced by procedures that record their words and
# answer from a state file; without tclsh those cases are NOT
# TESTED. So the rows check the decisions and the order of the
# scripts, not the tools: project creation, the block design,
# synthesis, implementation, the platform, the applications, and
# the download over JTAG are not part of this test.
# Compatible with macOS Bash 3.2.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RTL_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

command -v make >/dev/null 2>&1 || { echo "[ERROR] make not found."; exit 1; }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/rtl_project_flow_test.XXXXXX")" ||
    { echo "[ERROR] Cannot create a temporary directory."; exit 1; }
cleanup() {
    if [[ -n "$TMP" && -d "$TMP" ]]; then
        rm -rf "$TMP"
    fi
}
trap cleanup EXIT

unset MAKEFLAGS MAKEOVERRIDES MFLAGS GNUMAKEFLAGS MAKEFILES
unset CATEGORY KIND NAME PART LOCAL BOARD APP RUN_ARG_APP RTL_VIVADO_LOG_DIR

TMP_P="$(cd "$TMP" && pwd -P)"
WS="$TMP_P/ws"
PRJ="$WS/projects/t_sys"
BUILD="$PRJ/vivado/build/2023_1/zedboard"
SDK="$BUILD/t_sys.sdk"
FAKE="$TMP_P/fake"
OUT="$TMP/out.txt"
PASS=0
FAIL=0
SKIP=0

# ============================================================
# Test Helpers
# ============================================================

report() {
    if [[ "$1" == ok ]]; then
        echo "[PASS] $2"
        PASS=$((PASS+1))
    else
        echo "[FAIL] $2"
        sed 's/^/       | /' "$OUT"
        FAIL=$((FAIL+1))
    fi
}

not_tested() {
    echo "[NOT TESTED] $1 (tclsh not available)"
    SKIP=$((SKIP+1))
}

expect_ok() {
    local name="$1"; shift
    if "$@" >"$OUT" 2>&1; then report ok "$name"; else report fail "$name"; fi
}

expect_fail() {
    local name="$1" pattern="$2"; shift 2
    if "$@" >"$OUT" 2>&1; then
        report fail "$name (unexpected success)"
    elif ! grep -qE -- "$pattern" "$OUT"; then
        report fail "$name (message '$pattern' not found)"
    else
        report ok "$name"
    fi
}

expect_eq() {
    printf 'expected: %s\nactual  : %s\n' "$2" "$3" >"$OUT"
    if [[ "$2" == "$3" ]]; then report ok "$1"; else report fail "$1"; fi
}

# expect_grep <name> <pattern> <file>
expect_grep() {
    if grep -qE -- "$2" "$3" 2>"$OUT"; then
        report ok "$1"
    else
        { echo "pattern: $2"; echo "file   : $3"; } >"$OUT"
        report fail "$1"
    fi
}

# expect_absent <name> <path>
expect_absent() {
    if [[ -e "$2" || -L "$2" ]]; then
        ls -ld "$2" >"$OUT" 2>&1
        report fail "$1"
    else
        report ok "$1"
    fi
}

mk() { make -C "$PRJ" --no-print-directory "$@"; }

# Machine configuration of the temporary workspace:
# write_env <enable_vivado> <enable_sw> <sw_tool> <sw_version> [<vivado_version>]
write_env() {
    sed -e '/^export ENABLE_VIVADO=/d' -e '/^export VIVADO_VERSION=/d' \
        -e '/^export VIVADO_ROOT=/d' -e '/^export ENABLE_SW_TOOL=/d' \
        -e '/^export SW_TOOL=/d' -e '/^export SW_TOOL_VERSION=/d' \
        -e '/^export SW_TOOL_ROOT=/d' \
        -e 's/@ENABLE_[A-Z_]*@/0/' -e 's/@[A-Z_]*@//' \
        "$WS/common/templates/env.sh.example" > "$WS/local/env.sh"
    {
        printf 'export ENABLE_VIVADO=%s\n' "$1"
        printf 'export VIVADO_VERSION=%s\n' "${5:-2023.1}"
        printf 'export VIVADO_ROOT=%q\n' "$FAKE/vivado"
        printf 'export ENABLE_SW_TOOL=%s\n' "$2"
        printf 'export SW_TOOL=%s\n' "$3"
        printf 'export SW_TOOL_VERSION=%s\n' "$4"
        printf 'export SW_TOOL_ROOT=%q\n' "$FAKE/vitis"
    } >> "$WS/local/env.sh"
}

# The words of a recorded call list, one call per line.
calls() { cat "$FAKE/xsct_calls" 2>/dev/null; }

# ============================================================
# Setup
# ============================================================

echo "[INFO] Temporary workspace: $TMP"

mkdir -p "$WS/local" "$FAKE/vivado/bin" "$FAKE/vitis/bin" "$FAKE/bin" "$FAKE/nox"
cp "$RTL_ROOT/Makefile" "$WS/"
cp -R "$RTL_ROOT/common" "$WS/"
(cd "$RTL_ROOT" && find boards -name config.tcl) | while IFS= read -r f; do
    mkdir -p "$WS/$(dirname "$f")"
    cp "$RTL_ROOT/$f" "$WS/$f"
done
: > "$WS/common/scripts/local_projects.txt"

HAVE_TCL=0
TCLSH="$(command -v tclsh 2>/dev/null || true)"
if [[ -n "$TCLSH" ]]; then
    HAVE_TCL=1
else
    echo "[INFO] tclsh not available: the cases that run the Tcl scripts are NOT TESTED."
fi

# Stand-in for Vivado: records its arguments. When the file
# $FAKE/vivado_tcl exists and tclsh is available, it runs the
# script with the Vivado commands replaced by procedures that
# record their words and answer from the state $FAKE/vstate.tcl
# (array S), which is written back like a saved project.
: > "$FAKE/vivado/settings64.sh"
cat > "$FAKE/prelude_v.tcl" <<EOF
set ::fake_dir {$FAKE}
EOF
cat >> "$FAKE/prelude_v.tcl" <<'EOF'
array set S {version 2023.1 bd_files {} top {} wrapper_files {} cells 0 cell_fail 0
             validate_fail 0 synth_progress 0% impl_progress 0% impl_after 100%
             needs_refresh 0 status {write_bitstream Complete!} wns 1.5 whs 0.1
             run_dir /nonexistent}
set state_file [file join $::fake_dir vstate.tcl]
if {[file exists $state_file]} {
    source $state_file
}
proc vrecord {args} {
    set fh [open [file join $::fake_dir vivado_calls] a]
    puts $fh $args
    close $fh
}
foreach cmd {set_param open_project update_ip_catalog reset_run} {
    proc $cmd {args} "vrecord $cmd {*}\$args"
}
foreach cmd {wait_on_run open_bd_design save_bd_design add_files update_compile_order close_project} {
    proc $cmd {args} {}
}
proc version {args} { return $::S(version) }
proc current_project {} { return project }
proc current_fileset {} { return sources_1 }
proc get_runs {name} { return $name }
proc get_files {args} {
    # As the tool: the pattern is matched with the whole path.
    set pattern [lindex $args end]
    set found {}
    foreach file [concat $::S(bd_files) $::S(wrapper_files)] {
        if {[string match $pattern $file]} { lappend found $file }
    }
    return $found
}
proc set_property {name value object} {
    vrecord set_property $name $value $object
    if {$name eq "top"} { set ::S(top) $value }
}
proc get_property {name object} {
    switch -- $name {
        top           { return $::S(top) }
        PROGRESS      { return [expr {$object eq "impl_1" ? $::S(impl_progress) : $::S(synth_progress)}] }
        NEEDS_REFRESH { return $::S(needs_refresh) }
        STATUS        { return $::S(status) }
        STATS.WNS     { return $::S(wns) }
        STATS.WHS     { return $::S(whs) }
        DIRECTORY     { return $::S(run_dir) }
    }
    error "get_property: $name"
}
proc launch_runs {args} {
    vrecord launch_runs {*}$args
    set ::S(synth_progress) 100%
    set ::S(impl_progress) $::S(impl_after)
    set ::S(needs_refresh) 0
}
proc create_bd_design {name} { lappend ::S(bd_files) /fake/$name.bd }
proc create_bd_cell {args} {
    if {$::S(cell_fail)} { error "no such IP" }
    incr ::S(cells)
    return /cell$::S(cells)
}
proc get_bd_cells {args} {
    set cells {}
    for {set i 0} {$i < $::S(cells)} {incr i} { lappend cells cell$i }
    return $cells
}
proc validate_bd_design {} {
    if {$::S(validate_fail)} { error "validation failed" }
}
proc make_wrapper {args} {
    set bd [lindex $args [expr {[lsearch -exact $args -files] + 1}]]
    set ::S(wrapper_files) [list [file rootname $bd]_wrapper.v]
    return [lindex $::S(wrapper_files) 0]
}
proc write_hw_platform {args} {
    vrecord write_hw_platform {*}$args
    close [open [lindex $args end] w]
}
set script [lindex $argv 0]
set argv [lrange $argv 1 end]
set failed [catch {source $script} message]
set fh [open $state_file w]
puts $fh [list array set S [array get S]]
close $fh
if {$failed} {
    puts "ERROR: $message"
    exit 1
}
EOF
cat > "$FAKE/vivado/bin/vivado" <<EOF
#!/usr/bin/env bash
FAKE="$FAKE"
TCLSH="$TCLSH"
EOF
cat >> "$FAKE/vivado/bin/vivado" <<'EOF'
printf '%s\n' "$@" > "$FAKE/vivado_args"
if [[ -f "$FAKE/vivado_tcl" && -n "$TCLSH" ]]; then
    script=""
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -source) script="$2"; shift 2 ;;
            -tclargs) shift; break ;;
            *) shift ;;
        esac
    done
    : > "$FAKE/vivado_calls"
    exec "$TCLSH" "$FAKE/prelude_v.tcl" "$script" "$@"
fi
exit 0
EOF
# Stand-in for xsct: records its arguments, DISPLAY and whether it
# was started through xvfb-run; with tclsh it runs the script with
# the xsct commands replaced by procedures that record their words.
: > "$FAKE/vitis/settings64.sh"
cat > "$FAKE/prelude.tcl" <<EOF
set ::fake_dir {$FAKE}
EOF
cat >> "$FAKE/prelude.tcl" <<'EOF'
proc record {args} {
    set fh [open [file join $::fake_dir xsct_calls] a]
    puts $fh $args
    close $fh
}
foreach cmd {setws platform importsources connect targets rst fpga loadhw configparams
             dow con mwr bpadd bpremove bsp ps7_init ps7_post_config} {
    proc $cmd {args} "record $cmd {*}\$args; return 1"
}
# app build writes the ELF, as the tool does.
proc app {args} {
    record app {*}$args
    if {[lindex $args 0] eq "build" && ![file exists [file join $::fake_dir no_elf]]} {
        set name [lindex $args [expr {[lsearch -exact $args -name] + 1}]]
        set dir [file join [lindex [glob -directory [file join $::fake_dir .. ws projects] */vivado/build/*/*/*.sdk] 0] $name Debug]
        file mkdir $dir
        close [open [file join $dir $name.elf] w]
    }
}
set script [lindex $argv 0]
set argv [lrange $argv 1 end]
if {[catch {source $script} message]} {
    puts "ERROR: $message"
    exit 1
}
EOF
cat > "$FAKE/vitis/bin/xsct" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$@" > "$FAKE/xsct_args"
printf '%s' "\${DISPLAY-<unset>}" > "$FAKE/xsct_display"
printf '%s' "\${FAKE_XVFB-no}" > "$FAKE/xsct_xvfb"
: > "$FAKE/xsct_calls"
if [[ -n "$TCLSH" ]]; then
    exec "$TCLSH" "$FAKE/prelude.tcl" "\$@"
fi
exit 0
EOF
cat > "$FAKE/bin/xvfb-run" <<'EOF'
#!/usr/bin/env bash
[[ "$1" == -a ]] || { echo "xvfb-run: -a expected"; exit 9; }
shift
FAKE_XVFB=yes DISPLAY=:99 exec "$@"
EOF
chmod +x "$FAKE/vivado/bin/vivado" "$FAKE/vitis/bin/xsct" "$FAKE/bin/xvfb-run"
# A PATH without xvfb-run: only the tools the scripts need.
for tool in bash env sed make dirname cat rm mkdir; do
    ln -s "$(command -v "$tool")" "$FAKE/nox/$tool"
done

write_env 1 1 vitis_classic 2023.1
make -C "$WS" --no-print-directory project NAME=t_sys BOARD=zedboard > "$TMP/make_project.txt" 2>&1 ||
    { echo "[ERROR] make project failed:"; cat "$TMP/make_project.txt"; exit 1; }
cp "$PRJ/vivado/config.tcl" "$TMP/config.template"
APPDIR="$WS/src/app/t_sys"
FWD="src/fw/ai/peripheral/t_drv"
mkdir -p "$APPDIR/hello" "$APPDIR/second" "$WS/$FWD/common" "$WS/$FWD/standalone/src" \
    "$WS/src/fw/ai/peripheral/t_flat/standalone"
echo 'int main(void) { return 0; }' > "$APPDIR/hello/main.c"
echo 'int main(void) { return 0; }' > "$APPDIR/second/main.c"

# set_config <lines>: the template settings plus the given lines.
set_config() {
    { cat "$TMP/config.template"; printf '%s\n' "$@"; } > "$PRJ/vivado/config.tcl"
}
set_config 'set APP_PROC ps7_cortexa9_0' 'set APPS {hello second}'

# ============================================================
# Template and make targets
# ============================================================

expect_grep "template: APP_PROC setting" '^set APP_PROC ""$' "$TMP/config.template"
expect_grep "template: APPS setting" '^set APPS \{\}$' "$TMP/config.template"
expect_grep "template: APP_DRIVERS setting" '^set APP_DRIVERS \{\}$' "$TMP/config.template"
mk help > "$TMP/help.txt" 2>&1
for target in bitstream vitis run; do
    expect_grep "help: make $target" "^ make $target" "$TMP/help.txt"
done

expect_ok "bitstream: make bitstream starts Vivado" mk bitstream
expect_eq "bitstream: Vivado arguments" \
    "-mode batch -notrace -source $WS/common/tcl/build_project.tcl -tclargs $PRJ t_sys" \
    "$(grep -v -e '^-log$' -e '^-journal$' -e '^-tempDir$' -e '/local/logs/vivado/' "$FAKE/vivado_args" | tr '\n' ' ' | sed 's/ $//')"
write_env 0 1 vitis_classic 2023.1
expect_fail "bitstream: ENABLE_VIVADO=0" "Vivado is disabled" mk bitstream
write_env 1 1 vitis_classic 2023.1

# ============================================================
# run_xsct.sh
# ============================================================

XS="$WS/common/scripts/run_xsct.sh"
write_env 1 0 vitis_classic 2023.1
expect_fail "xsct: ENABLE_SW_TOOL=0" "software tool is disabled" "$XS" x.tcl
write_env 1 1 sdk 2019.1 2019.1
expect_fail "xsct: Xilinx SDK is not automated" "Only Vitis Classic 2023.1 is automated" "$XS" x.tcl
write_env 1 1 vitis_unified 2025.2 2025.2
expect_fail "xsct: Vitis Unified is not automated" "Only Vitis Classic 2023.1 is automated" "$XS" x.tcl
write_env 1 1 vitis_classic 2025.2 2025.2
expect_fail "xsct: another Vitis Classic version" "Only Vitis Classic 2023.1 is automated" "$XS" x.tcl
write_env 1 1 vitis_classic 2023.1 2025.2
expect_fail "xsct: VIVADO_VERSION differs" "VIVADO_VERSION \(2025.2\) and SW_TOOL_VERSION \(2023.1\) differ" "$XS" x.tcl
write_env 1 1 vitis_classic 2023.1
mv "$FAKE/vitis/settings64.sh" "$TMP/settings.off"
expect_fail "xsct: settings64.sh missing" "settings64.sh not found" "$XS" x.tcl
mv "$TMP/settings.off" "$FAKE/vitis/settings64.sh"
chmod -x "$FAKE/vitis/bin/xsct"
expect_fail "xsct: xsct not executable" "xsct executable not found" "$XS" x.tcl
chmod +x "$FAKE/vitis/bin/xsct"
rm -f "$FAKE/xsct_args"
expect_fail "xsct: no display and no xvfb-run" "needs an X display" \
    env -u DISPLAY PATH="$FAKE/nox" "$XS" x.tcl
expect_absent "xsct: not started without a display" "$FAKE/xsct_args"

echo 'puts "t_script: $argv"' > "$TMP/t_script.tcl"
expect_ok "xsct: with DISPLAY" env DISPLAY=:7 PATH="$FAKE/bin:$PATH" "$XS" "$TMP/t_script.tcl" 'a b' c
expect_eq "xsct: arguments passed unchanged" "$TMP/t_script.tcl|a b|c" "$(tr '\n' '|' < "$FAKE/xsct_args" | sed 's/|$//')"
expect_eq "xsct: DISPLAY kept" ":7 no" "$(cat "$FAKE/xsct_display") $(cat "$FAKE/xsct_xvfb")"
expect_ok "xsct: without DISPLAY, through xvfb-run" \
    env -u DISPLAY PATH="$FAKE/bin:$PATH" "$XS" "$TMP/t_script.tcl" 'a b' c
expect_eq "xsct: started by xvfb-run" ":99 yes" "$(cat "$FAKE/xsct_display") $(cat "$FAKE/xsct_xvfb")"
expect_eq "xsct: arguments through xvfb-run" "$TMP/t_script.tcl|a b|c" "$(tr '\n' '|' < "$FAKE/xsct_args" | sed 's/|$//')"

# make vitis and make run: arguments. APP is one word of data.
export DISPLAY=:7
mk vitis >/dev/null 2>&1
expect_eq "vitis: xsct arguments" "$WS/common/tcl/create_vitis.tcl|$PRJ|t_sys" \
    "$(tr '\n' '|' < "$FAKE/xsct_args" | sed 's/|$//')"
mk run APP=hello >/dev/null 2>&1
expect_eq "run: xsct arguments" "$WS/common/tcl/run_app.tcl|$PRJ|t_sys|hello" \
    "$(tr '\n' '|' < "$FAKE/xsct_args" | sed 's/|$//')"
mk run "APP=x; touch $TMP/injected" >/dev/null 2>&1
expect_eq "run: APP with shell text is one argument" \
    "$WS/common/tcl/run_app.tcl|$PRJ|t_sys|x; touch $TMP/injected" \
    "$(tr '\n' '|' < "$FAKE/xsct_args" | sed 's/|$//')"
expect_absent "run: APP text was not run" "$TMP/injected"
write_env 1 0 vitis_classic 2023.1
expect_fail "vitis: ENABLE_SW_TOOL=0" "software tool is disabled" mk vitis
expect_fail "run: ENABLE_SW_TOOL=0" "software tool is disabled" mk run APP=hello
write_env 1 1 vitis_classic 2023.1

# ============================================================
# create_vitis.tcl and run_app.tcl (run by tclsh)
# ============================================================

if [[ "$HAVE_TCL" != 1 ]]; then
    not_tested "tcl: checks and command sequence of make vitis and make run"
else
    rm -rf "$PRJ/vivado/build"

    # ---- make vitis: refusals, nothing created ----
    expect_fail "vitis: no hardware export" "Hardware export not found: .*t_sys.xsa \(run make bitstream first\)" mk vitis
    expect_absent "vitis: no workspace without the hardware export" "$SDK"
    mkdir -p "$BUILD"
    echo xsa > "$BUILD/t_sys.xsa"
    set_config 'set APPS {hello}'
    expect_fail "vitis: APP_PROC missing" "APP_PROC is not set" mk vitis
    set_config 'set APP_PROC ps7_cortexa9_0'
    expect_fail "vitis: APPS empty" "APPS is empty" mk vitis
    for bad in '1app' 'a-b' 'common' 't_sys' '../hello' 'a/b'; do
        set_config 'set APP_PROC ps7_cortexa9_0' "set APPS {hello $bad}"
        expect_fail "vitis: application name '$bad' refused" "Invalid application name in APPS" mk vitis
    done
    set_config 'set APP_PROC ps7_cortexa9_0' 'set APPS {hello none}'
    expect_fail "vitis: application without sources" "Application sources not found: src/app/t_sys/none" mk vitis
    set_config 'set APP_PROC ps7_cortexa9_0' 'set APPS {hello second hello}'
    expect_fail "vitis: application named twice" "APPS names the application 'hello' twice" mk vitis
    mkdir -p "$APPDIR/hello_system"
    set_config 'set APP_PROC ps7_cortexa9_0' 'set APPS {hello hello_system}'
    expect_fail "vitis: application with the name of a system project" \
        "'hello_system' is the system project of 'hello'" mk vitis
    rmdir "$APPDIR/hello_system"
    for bad in "$WS/$FWD" "../$FWD" "src/fw/ai/peripheral/../peripheral/t_drv" 'src/fw/ai/peripheral' \
        'src/app/t_sys' "$FWD/common" 'src/fw/other/peripheral/t_drv' 'src/hdl/ai/peripheral/t_drv'; do
        set_config 'set APP_PROC ps7_cortexa9_0' 'set APPS {hello}' "set APP_DRIVERS {$bad}"
        expect_fail "vitis: APP_DRIVERS entry '${bad#"$WS"/}' refused" "Invalid entry in APP_DRIVERS" mk vitis
    done
    # No symbolic link on the way to the application sources.
    mv "$APPDIR/hello" "$TMP/hello.off"
    ln -s "$TMP/hello.off" "$APPDIR/hello"
    set_config 'set APP_PROC ps7_cortexa9_0' 'set APPS {hello}'
    expect_fail "vitis: application directory that is a symbolic link" \
        "Symbolic link on the way to the application sources: src/app/t_sys/hello" mk vitis
    rm -f "$APPDIR/hello"
    mv "$TMP/hello.off" "$APPDIR/hello"
    HAD_COMMON=0
    if [[ -d "$APPDIR/common" ]]; then HAD_COMMON=1; mv "$APPDIR/common" "$TMP/app_common.off"; else mkdir "$TMP/app_common.off"; fi
    ln -s "$TMP/app_common.off" "$APPDIR/common"
    expect_fail "vitis: shared application directory that is a symbolic link" \
        "Symbolic link on the way to the application sources: src/app/t_sys/common" mk vitis
    rm -f "$APPDIR/common"
    if [[ $HAD_COMMON -eq 1 ]]; then mv "$TMP/app_common.off" "$APPDIR/common"; fi
    # No symbolic link on the way to the driver sources.
    ln -s "$WS/$FWD" "$WS/src/fw/ai/peripheral/t_lnk"
    set_config 'set APP_PROC ps7_cortexa9_0' 'set APPS {hello}' 'set APP_DRIVERS {src/fw/ai/peripheral/t_lnk}'
    expect_fail "vitis: driver directory that is a symbolic link" "Symbolic link on the way to the driver sources" mk vitis
    rm -f "$WS/src/fw/ai/peripheral/t_lnk"
    mv "$WS/$FWD/standalone/src" "$TMP/drv_src.off"
    ln -s "$TMP/drv_src.off" "$WS/$FWD/standalone/src"
    set_config 'set APP_PROC ps7_cortexa9_0' 'set APPS {hello}' "set APP_DRIVERS {$FWD}"
    expect_fail "vitis: standalone/src that is a symbolic link" "Symbolic link on the way to the driver sources" mk vitis
    rm -f "$WS/$FWD/standalone/src"
    mv "$TMP/drv_src.off" "$WS/$FWD/standalone/src"
    mv "$WS/src/fw/ai" "$TMP/fw_ai.off"
    ln -s "$TMP/fw_ai.off" "$WS/src/fw/ai"
    expect_fail "vitis: kind directory that is a symbolic link" "Symbolic link on the way to the driver sources" mk vitis
    rm -f "$WS/src/fw/ai"
    mv "$TMP/fw_ai.off" "$WS/src/fw/ai"
    set_config 'set APP_PROC ps7_cortexa9_0' 'set APPS {hello}' 'set APP_DRIVERS {src/fw/ai/peripheral/none}'
    expect_fail "vitis: driver directory missing" "Driver directory not found: src/fw/ai/peripheral/none" mk vitis
    expect_absent "vitis: no workspace after the refusals" "$SDK"
    expect_eq "vitis: no xsct command after the refusals" "" "$(calls)"

    # ---- make vitis: command sequence ----
    mkdir -p "$APPDIR/common"
    echo '/* linker script */' > "$APPDIR/second/lscript.ld"
    echo 'bsp config stdout ps7_uart_1' > "$PRJ/vivado/bsp.tcl"
    set_config 'set APP_PROC ps7_cortexa9_0' 'set APPS {hello second}' \
        "set APP_DRIVERS {$FWD src/fw/ai/peripheral/t_flat}"
    expect_ok "vitis: make vitis succeeds" mk vitis
    cp "$FAKE/xsct_calls" "$TMP/vitis_calls.txt"
    expect_eq "vitis: workspace, platform, BSP script, generate (in this order)" \
        "setws $SDK|platform create -name t_sys -hw $BUILD/t_sys.xsa -proc ps7_cortexa9_0 -os standalone -out $SDK|bsp config stdout ps7_uart_1|platform write|platform generate" \
        "$(sed -n 1,5p "$TMP/vitis_calls.txt" | tr '\n' '|' | sed 's/|$//')"
    expect_grep "vitis: application created from the template" \
        "^app create -name hello -platform t_sys -proc ps7_cortexa9_0 -os standalone -lang c -template \{Empty Application\(C\)\}$" "$TMP/vitis_calls.txt"
    for dir in "$APPDIR/hello" "$APPDIR/common" "$WS/$FWD/common" "$WS/$FWD/standalone/src" \
        "$WS/src/fw/ai/peripheral/t_flat/standalone"; do
        expect_grep "vitis: hello links ${dir#"$WS"/}" "^importsources -name hello -path $dir -soft-link$" "$TMP/vitis_calls.txt"
        expect_grep "vitis: hello include path ${dir#"$WS"/}" "^app config -name hello -add include-path $dir$" "$TMP/vitis_calls.txt"
    done
    expect_eq "vitis: second does not link the sources of hello" "0" \
        "$(grep -c -- "-name second -path $APPDIR/hello " "$TMP/vitis_calls.txt")"
    expect_grep "vitis: linker script of second" "^app config -name second -set linker-script $APPDIR/second/lscript.ld$" "$TMP/vitis_calls.txt"
    expect_eq "vitis: no linker script setting for hello" "0" \
        "$(grep -c -- "-name hello -set linker-script" "$TMP/vitis_calls.txt")"
    expect_eq "vitis: both applications built" "app build -name hello|app build -name second" \
        "$(grep '^app build' "$TMP/vitis_calls.txt" | tr '\n' '|' | sed 's/|$//')"
    expect_fail "vitis: an existing workspace is never overwritten" "Workspace already exists" mk vitis
    expect_eq "vitis: no xsct command for an existing workspace" "" "$(calls)"
    rm -rf "$SDK"
    : > "$FAKE/no_elf"
    expect_fail "vitis: build without an ELF" "The build did not produce .*hello.elf" mk vitis
    rm -f "$FAKE/no_elf"
    rm -rf "$SDK"
    expect_ok "vitis: workspace for the run cases" mk vitis

    # ---- make run ----
    expect_fail "run: APP missing" "APP must be one of APPS" mk run
    expect_fail "run: APP not in APPS" "APP must be one of APPS" mk run APP=other
    mv "$SDK/hello/Debug/hello.elf" "$TMP/hello.elf.off"
    expect_fail "run: no ELF" "Not found: .*hello.elf \(run make bitstream and make vitis first\)" mk run APP=hello
    mv "$TMP/hello.elf.off" "$SDK/hello/Debug/hello.elf"
    expect_fail "run: no hardware export in the platform" "Not found: .*t_sys.sdk/t_sys/hw/t_sys.xsa" mk run APP=hello
    mkdir -p "$SDK/t_sys/hw"
    # The export of the build directory is "xsa": same size, other
    # content, then another size.
    echo xsb > "$SDK/t_sys/hw/t_sys.xsa"
    expect_fail "run: hardware export changed after make vitis (content)" \
        "The hardware export changed after make vitis: remove t_sys.sdk/" mk run APP=hello
    echo longer > "$SDK/t_sys/hw/t_sys.xsa"
    expect_fail "run: hardware export changed after make vitis (size)" \
        "The hardware export changed after make vitis" mk run APP=hello
    cp "$BUILD/t_sys.xsa" "$SDK/t_sys/hw/t_sys.xsa"
    expect_fail "run: no bitstream in the platform" "Expected one bitstream" mk run APP=hello
    echo bit > "$SDK/t_sys/hw/t_sys.bit"
    expect_fail "run: no ps7_init.tcl" "Not found: .*ps7_init.tcl" mk run APP=hello
    expect_eq "run: no xsct command after the refusals" "" "$(calls)"
    echo '# ps7 init' > "$SDK/t_sys/hw/ps7_init.tcl"
    echo 'record hook hello' > "$PRJ/vivado/run_hello.tcl"
    expect_ok "run: Zynq-7000 application started" mk run APP=hello
    cp "$FAKE/xsct_calls" "$TMP/run7_calls.txt"
    expect_eq "run: Zynq-7000 sequence" \
        "connect|rst -system|fpga -file $SDK/t_sys/hw/t_sys.bit|loadhw|ps7_init|ps7_post_config|dow $SDK/hello/Debug/hello.elf|con|hook hello" \
        "$(grep -v -e '^targets ' -e '^configparams ' "$TMP/run7_calls.txt" | sed 's/^loadhw .*/loadhw/' | tr '\n' '|' | sed 's/|$//')"
    expect_grep "run: hardware description of the platform" "^loadhw -hw $SDK/t_sys/hw/t_sys.xsa " "$TMP/run7_calls.txt"
    expect_ok "run: application without a result script" mk run APP=second
    expect_eq "run: no hook for second" "0" "$(grep -c '^hook' "$FAKE/xsct_calls")"

    set_config 'set APP_PROC psu_cortexa53_0' 'set APPS {hello}'
    expect_fail "run: Zynq UltraScale+ without the FSBL" "Not found: .*fsbl.elf" mk run APP=hello
    mkdir -p "$SDK/t_sys/export/t_sys/sw/t_sys/boot"
    echo fsbl > "$SDK/t_sys/export/t_sys/sw/t_sys/boot/fsbl.elf"
    expect_ok "run: Zynq UltraScale+ application started" mk run APP=hello
    cp "$FAKE/xsct_calls" "$TMP/runu_calls.txt"
    expect_eq "run: Zynq UltraScale+ sequence" \
        "connect|mwr 0xffca0010 0x0|mwr 0xff5e0200 0x0100|rst -system|fpga -file $SDK/t_sys/hw/t_sys.bit|loadhw|rst -processor|dow $SDK/t_sys/export/t_sys/sw/t_sys/boot/fsbl.elf|bpadd -addr &XFsbl_Exit|con -block -timeout 60|bpremove 1|rst -processor|dow $SDK/hello/Debug/hello.elf|con|hook hello" \
        "$(grep -v -e '^targets ' -e '^configparams ' "$TMP/runu_calls.txt" | sed 's/^loadhw .*/loadhw/' | tr '\n' '|' | sed 's/|$//')"
    set_config 'set APP_PROC psu_cortexr5_0' 'set APPS {hello}'
    expect_fail "run: other processor" "NOT IMPLEMENTED for the processor 'psu_cortexr5_0'" mk run APP=hello
    expect_eq "run: no xsct command for another processor" "" "$(calls)"

    # ---- make bitstream: decisions of build_project.tcl ----
    VST="$FAKE/vstate.tcl"
    BD="$PRJ/vivado/bd.tcl"
    vcalls() { cat "$FAKE/vivado_calls" 2>/dev/null; }
    # fresh [<state line> ...]: an existing empty project and a new state.
    fresh() {
        rm -rf "$PRJ/vivado/build"
        mkdir -p "$BUILD"
        : > "$BUILD/t_sys.xpr"
        if [[ $# -gt 0 ]]; then printf '%s\n' "$@" > "$VST"; else rm -f "$VST"; fi
    }
    # env_counts <FPGA_BUILD_JOBS> <VIVADO_MAX_THREADS>
    env_counts() {
        write_env 1 1 vitis_classic 2023.1
        printf 'export FPGA_BUILD_JOBS=%q\nexport VIVADO_MAX_THREADS=%q\n' "$1" "$2" >> "$WS/local/env.sh"
    }
    good_bd() { printf 'create_bd_design t_bd\ncreate_bd_cell -type ip -vlnv x:y:z:1.0 ps\n' > "$BD"; }
    : > "$FAKE/vivado_tcl"
    set_config
    rm -f "$PRJ/vivado/bsp.tcl" "$BD"

    fresh 'set S(version) 2025.2'
    expect_fail "bitstream: another Vivado version" "automated for Vivado 2023.1 only \(running: Vivado 2025.2\)" mk bitstream
    fresh
    expect_fail "bitstream: no block design and no vivado/bd.tcl" "Block design script not found" mk bitstream

    good_bd
    env_counts 5 3
    fresh
    expect_ok "bitstream: build of a new block design" mk bitstream
    cp "$OUT" "$TMP/bit_out.txt"
    cp "$FAKE/vivado_calls" "$TMP/bit_calls.txt"
    expect_grep "bitstream: thread limit of the session" "^set_param general.maxThreads 3$" "$TMP/bit_calls.txt"
    expect_grep "bitstream: wrapper is the top" "^set_property top t_bd_wrapper sources_1$" "$TMP/bit_calls.txt"
    expect_grep "bitstream: runs with FPGA_BUILD_JOBS" "^launch_runs impl_1 -to_step write_bitstream -jobs 5$" "$TMP/bit_calls.txt"
    expect_eq "bitstream: no reset of a run that never ran" "0" "$(grep -c '^reset_run' "$TMP/bit_calls.txt")"
    expect_grep "bitstream: hardware export with the bitstream" \
        "^write_hw_platform -fixed -include_bit -force $BUILD/t_sys.xsa$" "$TMP/bit_calls.txt"
    expect_grep "bitstream: timing line" "^TIMING: WNS=1.5 ns WHS=0.1 ns$" "$TMP/bit_out.txt"
    expect_eq "bitstream: no timing warning" "0" "$(grep -c 'Timing is not met' "$TMP/bit_out.txt")"
    expect_grep "bitstream: no released IP is said" "No released IP for this Vivado version: ip/hanaesori/2023_1/" "$TMP/bit_out.txt"
    expect_eq "bitstream: no IP repository set" "0" "$(grep -c 'ip_repo_paths' "$TMP/bit_calls.txt")"

    # A finished project: nothing is built again.
    mkdir -p "$WS/ip/hanaesori/2023_1"
    rm -f "$BUILD/t_sys.xsa"
    expect_ok "bitstream: finished project" mk bitstream
    expect_eq "bitstream: finished project is not built again" "0" "$(vcalls | grep -c '^launch_runs')"
    expect_eq "bitstream: its missing export is written" "1" "$(vcalls | grep -c '^write_hw_platform')"
    expect_grep "bitstream: IP repository of this Vivado version" \
        "^set_property ip_repo_paths $WS/ip/hanaesori/2023_1 project$" "$FAKE/vivado_calls"
    rmdir "$WS/ip/hanaesori/2023_1" "$WS/ip/hanaesori" "$WS/ip"
    expect_ok "bitstream: finished project with its export" mk bitstream
    expect_eq "bitstream: the kept export is said" "1" "$(grep -c 'Hardware export (unchanged)' "$OUT")"
    expect_eq "bitstream: an export that is present is kept" "0" "$(vcalls | grep -c '^write_hw_platform')"
    mkdir -p "$BUILD/runs"
    echo bit > "$BUILD/runs/t_bd_wrapper.bit"
    touch -d '2020-01-01 00:00:00' "$BUILD/t_sys.xsa"
    echo "set S(run_dir) $BUILD/runs" >> "$VST"
    expect_ok "bitstream: bitstream newer than the export" mk bitstream
    expect_eq "bitstream: the older export is written again" "1" "$(vcalls | grep -c '^write_hw_platform')"
    expect_ok "bitstream: bitstream older than the export" mk bitstream
    expect_eq "bitstream: the newer export is kept" "0" "$(vcalls | grep -c '^write_hw_platform')"
    rm -rf "$BUILD/runs"
    echo 'set S(needs_refresh) 1' >> "$VST"
    expect_ok "bitstream: project that is out of date" mk bitstream
    expect_eq "bitstream: out of date: export written" "1" "$(vcalls | grep -c '^write_hw_platform')"
    expect_eq "bitstream: out of date: synthesis reset, runs started" "reset_run synth_1|launch_runs impl_1 -to_step write_bitstream -jobs 5" \
        "$(vcalls | grep -e '^reset_run' -e '^launch_runs' | tr '\n' '|' | sed 's/|$//')"

    # Counts from the machine configuration: defaults and the cap.
    for spec in 'abc:99:2:32' '0:0:2:2' ':  :2:2' '7:-1:7:2'; do
        IFS=: read -r jobs threads want_jobs want_threads <<< "$spec"
        env_counts "$jobs" "$threads"
        fresh
        expect_ok "bitstream: FPGA_BUILD_JOBS='$jobs' VIVADO_MAX_THREADS='$threads'" mk bitstream
        expect_eq "bitstream: gives -jobs $want_jobs and $want_threads threads" \
            "set_param general.maxThreads $want_threads|launch_runs impl_1 -to_step write_bitstream -jobs $want_jobs" \
            "$(vcalls | grep -e '^set_param' -e '^launch_runs' | tr '\n' '|' | sed 's/|$//')"
    done
    write_env 1 1 vitis_classic 2023.1

    # A run that stops in the block design step leaves a design
    # without its wrapper: the next run refuses the project.
    UNFINISHED="block design of an unfinished run \(its wrapper is not the top\): remove vivado/build/2023_1/zedboard/ and run make bitstream again"
    printf 'create_bd_design t_bd\ncreate_bd_cell -type ip -vlnv x:y:z:1.0 ps\nreturn 2\n' > "$BD"
    fresh
    expect_fail "bitstream: vivado/bd.tcl returns 2" "vivado/bd.tcl reported an error \(return value 2\)" mk bitstream
    good_bd
    expect_fail "bitstream: rerun after that" "$UNFINISHED" mk bitstream
    expect_eq "bitstream: no run started for the unfinished project" "0" "$(vcalls | grep -c '^launch_runs')"
    fresh 'set S(cell_fail) 1'
    expect_fail "bitstream: a cell of vivado/bd.tcl fails" "no such IP" mk bitstream
    echo 'set S(cell_fail) 0' >> "$VST"
    expect_fail "bitstream: rerun after the failed cell" "$UNFINISHED" mk bitstream
    fresh 'set S(validate_fail) 1'
    expect_fail "bitstream: validation fails" "validation failed" mk bitstream
    echo 'set S(validate_fail) 0' >> "$VST"
    expect_fail "bitstream: rerun after the failed validation" "$UNFINISHED" mk bitstream
    # Each condition of that refusal alone, for a project that
    # holds a block design already.
    good_bd
    fresh 'set S(bd_files) {/fake/t_bd.bd}' 'set S(wrapper_files) {/fake/t_bd_wrapper.v}' 'set S(top) t_other'
    expect_fail "bitstream: existing design whose wrapper is not the top" "$UNFINISHED" mk bitstream
    fresh 'set S(bd_files) {/fake/t_bd.bd}' 'set S(top) t_bd_wrapper'
    expect_fail "bitstream: existing design without its wrapper file" "$UNFINISHED" mk bitstream
    fresh 'set S(bd_files) {/fake/t_bd.bd /fake/t_b.bd}' 'set S(wrapper_files) {/fake/t_bd_wrapper.v}' 'set S(top) t_bd_wrapper'
    expect_fail "bitstream: two existing designs" "$UNFINISHED" mk bitstream
    expect_eq "bitstream: no run started for these projects" "0" "$(vcalls | grep -c '^launch_runs')"
    fresh 'set S(bd_files) {/fake/t_bd.bd}' 'set S(wrapper_files) {/fake/t_bd_wrapper.v}' 'set S(top) t_bd_wrapper'
    expect_ok "bitstream: existing design with its wrapper as the top" mk bitstream
    printf 'create_bd_design t_a\ncreate_bd_design t_b\n' > "$BD"
    fresh
    expect_fail "bitstream: two block designs" "must create exactly one block design \(found 2\)" mk bitstream
    printf '# nothing\n' > "$BD"
    fresh
    expect_fail "bitstream: no block design" "must create exactly one block design \(found 0\)" mk bitstream
    printf 'create_bd_design t_bd\n' > "$BD"
    fresh
    expect_fail "bitstream: block design without a cell" "has no cell" mk bitstream
    expect_eq "bitstream: no run started after the refusals" "0" "$(vcalls | grep -c '^launch_runs')"

    # Results of the runs.
    good_bd
    fresh 'set S(impl_after) 87%' 'set S(status) {route_design ERROR}'
    expect_fail "bitstream: implementation does not finish" "Implementation did not finish: route_design ERROR" mk bitstream
    expect_absent "bitstream: no export after a failed run" "$BUILD/t_sys.xsa"
    fresh 'set S(wns) -0.25'
    expect_ok "bitstream: negative slack does not stop the build" mk bitstream
    cp "$OUT" "$TMP/bit_wns.txt"
    expect_grep "bitstream: timing warning" "WARNING: \[RTL\] Timing is not met \(WNS=-0.25 ns" "$TMP/bit_wns.txt"
    fresh 'set S(wns) {}' 'set S(whs) {}'
    expect_ok "bitstream: no slack values" mk bitstream
    expect_eq "bitstream: no warning without slack values" "0" "$(grep -c 'Timing is not met' "$OUT")"
    rm -f "$FAKE/vivado_tcl"
fi

# ============================================================
# Summary
# ============================================================

echo
echo "Project Flow Test: $PASS passed, $FAIL failed, $SKIP not tested"
if (( FAIL > 0 )); then
    exit 1
fi

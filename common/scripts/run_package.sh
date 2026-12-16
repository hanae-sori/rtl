#!/usr/bin/env bash

set -euo pipefail

# ============================================================
# RTL Workspace IP Packaging and Local Release
# ============================================================
# Usage: run_package.sh <package|release>
# Called by common/make/ip.mk (make package, make release), which
# passes the inputs as environment variables, never as shell text:
#   PKG_ARG_PROJECT   Project directory
#                     (ip_projects/<kind>/<category>/<ip_name>).
#   PKG_ARG_SHARED    1 when PROJECT_NAME is common: the shared
#                     project of a category, like the place
#                     ip_projects/<kind>/<category>/common, is
#                     refused (it is not one IP).
#   PKG_ARG_KIND      HDL_KIND of the project Makefile.
#   PKG_ARG_CATEGORY  HDL_CATEGORY of the project Makefile.
#   PKG_ARG_TOP       Top module (HDL_TOP).
#   PKG_ARG_FILES     .sv and .v files (HDL_FILES).
#
# package: packages the IP with Vivado (common/tcl/package_ip.tcl)
#   into vivado/build/<ver>/<fpga_part>/package/ and writes
#   reports/resource/PACKAGE.md. The sources go into the package as
#   they are (no encryption), so only the kinds import and ai are
#   packaged, and every file of HDL_FILES must lie below the
#   language directories of the workspace src/hdl/import/ or
#   src/hdl/ai/. The top is a plain Verilog wrapper: HDL_FILES must
#   hold a file <HDL_TOP>.v (make ip generates <ip_name>_wrapper.v).
#   The headers (.vh .svh) directly in the include/ of
#   the IP are given to Vivado with them. A standalone driver
#   (src/fw/<kind>/<category>/<ip_name>/standalone/data and src)
#   becomes drivers/<ip_name>_v<major>_<minor>/ of the package.
#   No symbolic link may lie on the way to a header or below the
#   driver directories and the project's package/. After the run
#   the package may hold only component.xml, src/ (each file equal
#   to a checked design file or header), the driver, the
#   customization GUI and bd/bd.tcl; else the target fails. Two
#   packaged files must not have the same name. A failed run
#   leaves no summary, and the package that it wrote is removed
#   (the package of an earlier run may stay when the run stops
#   before the tool names its package; make release refuses it
#   without the summary).
# release: copies that package to
#   ip/hanaesori/<ver>/<ip_name>_v<major>_<minor>/. Only with
#   ALLOW_IP_RELEASE=1 in local/env.sh, never over an existing
#   release, and never for an IP of the release list (a release
#   that is uploaded holds encrypted sources only). The package is
#   the one that the summary names (tool version, place, file
#   list); the content of its files is not checked again.
# Compatible with macOS Bash 3.2.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
RTL_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd -P)"

# Lists are split on white space only, never expanded as patterns.
set -f
shopt -u nocasematch

die() {
    echo "[ERROR] $*" >&2
    exit 1
}

MODE="${1:-}"
case "$MODE" in
    package|release) ;;
    *) die "Usage: run 'make package' or 'make release' in an IP project (common/make/ip.mk sets PKG_ARG_*)." ;;
esac
[[ -n "${PKG_ARG_PROJECT:-}" ]] ||
    die "Usage: run 'make package' or 'make release' in an IP project (common/make/ip.mk sets PKG_ARG_*)."

PROJECT_DIR="$(cd -P -- "$PKG_ARG_PROJECT" 2>/dev/null && pwd -P)" ||
    die "Project directory not found: $PKG_ARG_PROJECT"
# Only ip_projects/<kind>/<category>/<ip_name> (physical path) with
# a Makefile, never a hidden name. The path tells the kind.
IP_DIR_PATTERN='^([^/.][^/]*)/([^/.][^/]*)/([^/.][^/]*)$'
IP_REL="${PROJECT_DIR#"$RTL_ROOT"/ip_projects/}"
if [[ "$IP_REL" == "$PROJECT_DIR" || ! "$IP_REL" =~ $IP_DIR_PATTERN ||
    ! -f "$PROJECT_DIR/Makefile" ]]; then
    die "Not an IP project directory (ip_projects/<kind>/<category>/<ip_name>): $PKG_ARG_PROJECT"
fi
KIND="${BASH_REMATCH[1]}"
CATEGORY="${BASH_REMATCH[2]}"
NAME="${BASH_REMATCH[3]}"
# The shared project of a category (PROJECT_NAME common, or the
# place ip_projects/<kind>/<category>/common) is not one IP.
if [[ "$NAME" == common ]]; then
    die "ip_projects/$KIND/$CATEGORY/$NAME is the shared project of a category: it is not one IP and is not packaged or released."
fi
if [[ -n "${PKG_ARG_SHARED:-}" ]]; then
    die "PROJECT_NAME common names the shared project of a category: it is not one IP and is not packaged or released."
fi
if [[ "${PKG_ARG_KIND:-}" != "$KIND" || "${PKG_ARG_CATEGORY:-}" != "$CATEGORY" ]]; then
    die "HDL_KIND and HDL_CATEGORY of the project Makefile do not match its place ip_projects/$KIND/$CATEGORY/$NAME."
fi
case "$KIND" in
    import|ai) ;;
    private)
        die "An IP of the kind private is not packaged: its sources would go into the package as they are, and the encryption flow is NOT IMPLEMENTED." ;;
    *)
        die "Unknown kind '$KIND' (expected import or ai)." ;;
esac
cd "$PROJECT_DIR"

# Value of a simple "set KEY value" line in a Tcl settings file.
tcl_value() {
    local value
    value="$(sed -n "s/^set $2[[:space:]][[:space:]]*//p" "$1" | head -n 1)"
    value="${value%%[[:space:]]*}"
    value="${value#\"}"; value="${value%\"}"
    value="${value#\{}"; value="${value%\}}"
    printf '%s' "$value"
}

# Physical absolute path of an existing file.
abs_path() {
    printf '%s/%s' "$(cd -P -- "$(dirname -- "$1")" && pwd -P)" "$(basename -- "$1")"
}

# True when a symbolic link lies at or below one of the paths
# (those that exist). A link could name a file outside the places
# that may be packaged.
has_link() {
    local p
    for p in "$@"; do
        if [[ -L "$p" ]]; then
            return 0
        fi
        if [[ -e "$p" && -n "$(find "$p" -type l 2>/dev/null | head -n 1)" ]]; then
            return 0
        fi
    done
    return 1
}

# True for a directory that is reached without a symbolic link.
plain_dir() {
    [[ -d "$1" && ! -L "$1" && "$(cd -P -- "$1" 2>/dev/null && pwd -P)" == "$1" ]]
}

# Regular files below a directory, relative names, sorted.
list_files() {
    (cd -- "$1" && find . -type f | sed 's|^\./||' | LC_ALL=C sort)
}

# Value of a "- Key       : value" line of the summary.
summary_value() {
    sed -n "s/^- $1 *: //p" "$SUMMARY" | head -n 1
}

PKG_CONFIG="package/config.tcl"
[[ -f "$PKG_CONFIG" ]] || die "Settings file not found: $PKG_CONFIG"
IP_NAME="$(tcl_value "$PKG_CONFIG" IP_NAME)"
IP_VERSION="$(tcl_value "$PKG_CONFIG" IP_VERSION)"
[[ "$IP_NAME" =~ ^[A-Za-z][A-Za-z0-9_]*$ ]] ||
    die "Invalid IP_NAME in $PKG_CONFIG."
[[ "$IP_VERSION" =~ ^([0-9]+)\.([0-9]+)$ ]] ||
    die "Invalid IP_VERSION in $PKG_CONFIG (expected <major>.<minor>, digits)."
VER_DIR="${IP_NAME}_v${BASH_REMATCH[1]}_${BASH_REMATCH[2]}"

REPORT_DIR="reports/resource"
SUMMARY="$REPORT_DIR/PACKAGE.md"
# Outputs stay inside the project: no symbolic links.
for p in reports "$REPORT_DIR" "$SUMMARY" vivado vivado/build; do
    if [[ -L "$p" ]]; then
        die "Output path must not be a symbolic link: $p"
    fi
done

# ============================================================
# Release
# ============================================================

if [[ "$MODE" == release ]]; then
    source "$SCRIPT_DIR/load_env.sh"
    rtl_load_env
    if [[ "${ALLOW_IP_RELEASE:-0}" != 1 ]]; then
        die "IP release is not allowed on this machine (ALLOW_IP_RELEASE in local/env.sh)."
    fi
    if [[ "${ENABLE_VIVADO:-0}" != 1 || -z "${VIVADO_VERSION:-}" ]]; then
        die "Vivado is disabled on this machine: the release directory is named after its version."
    fi
    names="$("$SCRIPT_DIR/upload_list.sh" releases)" ||
        die "The release list is refused (see above); nothing was released."
    while IFS= read -r line; do
        if [[ "$line" == "$IP_NAME" ]]; then
            die "'$IP_NAME' is in the release list: its release is uploaded and must hold encrypted sources only; a plain package is not released."
        fi
    done <<< "$names"
    [[ "$VIVADO_VERSION" =~ ^[0-9]+\.[0-9]+$ ]] || die "Invalid VIVADO_VERSION in local/env.sh."
    VER="${VIVADO_VERSION//./_}"
    # The summary of the last make package run names the package:
    # name, version, tool version, place, and files.
    vlnv=""
    tool=""
    PACKAGE=""
    if [[ -f "$SUMMARY" ]]; then
        vlnv="$(summary_value VLNV)"
        tool="$(summary_value Tool)"
        PACKAGE="$(summary_value Output)"
    fi
    if [[ -z "$vlnv" ]] || ! grep -qxF -- "- Integrity : PASS" "$SUMMARY" ||
       [[ "$vlnv" != *":$IP_NAME:$IP_VERSION" || "$tool" != "Vivado $VIVADO_VERSION" ]]; then
        die "$SUMMARY does not report a passed integrity check of $IP_NAME $IP_VERSION with Vivado $VIVADO_VERSION (run make package again)."
    fi
    [[ "$PACKAGE" =~ ^vivado/build/$VER/[A-Za-z0-9][A-Za-z0-9-]*/package/$ ]] ||
        die "$SUMMARY names no package of Vivado $VIVADO_VERSION (run make package again)."
    PACKAGE="${PACKAGE%/}"
    if ! plain_dir "$PROJECT_DIR/$PACKAGE" || [[ ! -f "$PACKAGE/component.xml" ]]; then
        die "No package found: $PACKAGE/component.xml (run make package first)."
    fi
    if has_link "$PACKAGE"; then
        die "Symbolic link in the package: $PACKAGE (run make package again)."
    fi
    if [[ "$(list_files "$PACKAGE")" != "$(sed -n 's/^- \([^ ]*\)$/\1/p' "$SUMMARY" | LC_ALL=C sort)" ]]; then
        die "The package $PACKAGE does not hold the files that $SUMMARY lists (run make package again)."
    fi
    PARENT="$RTL_ROOT/ip/hanaesori/$VER"
    DEST="$PARENT/$VER_DIR"
    if [[ -e "$DEST" || -L "$DEST" ]]; then
        die "Release already exists: ip/hanaesori/$VER/$VER_DIR (a released version is never overwritten; raise IP_VERSION)."
    fi
    for p in "$RTL_ROOT/ip" "$RTL_ROOT/ip/hanaesori" "$PARENT"; do
        if [[ -L "$p" ]]; then
            die "Release path must not be a symbolic link: ${p#"$RTL_ROOT"/}"
        fi
    done
    mkdir -p "$PARENT"
    STAGE="$(mktemp -d "$PARENT/.${VER_DIR}.XXXXXX")" || die "Cannot create the release directory."
    trap 'rm -rf "$STAGE"' EXIT
    cp -R "$PACKAGE/." "$STAGE/"
    chmod "$(printf '%03o' $(( 0777 & ~0$(umask) )))" "$STAGE"
    if [[ -e "$DEST" || -L "$DEST" ]]; then
        die "Release already exists: ip/hanaesori/$VER/$VER_DIR"
    fi
    mv "$STAGE" "$DEST"
    trap - EXIT
    echo "[INFO] Released (plain sources, local only): ip/hanaesori/$VER/$VER_DIR"
    echo "[INFO] It is not uploaded: '$IP_NAME' is not in the release list common/scripts/upload_releases.conf."
    exit 0
fi

# ============================================================
# Package: check inputs
# ============================================================

# A summary of an earlier run never stands for this one, also
# when this run stops at a check below.
rm -f "$SUMMARY"

TOP="${PKG_ARG_TOP:-}"
[[ -n "$TOP" ]] || die "HDL_TOP is not set in the project Makefile."
[[ "$TOP" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || die "Invalid HDL_TOP: '$TOP'"

set -- ${PKG_ARG_FILES:-}
[[ $# -gt 0 ]] || die "HDL_FILES is empty in the project Makefile."

# The places whose code may be packaged as it is, below the
# workspace src/hdl.
PLAIN_PATTERN='^(import|ai)/(v_src|vhd_src)/.'
NL='
'
FILES=""
for f in "$@"; do
    [[ "$f" == *.sv || "$f" == *.v ]] ||
        die "HDL_FILES accepts only .sv and .v files: $f"
    [[ ! -L "$f" ]] || die "HDL file must not be a symbolic link: $f"
    [[ -f "$f" ]] || die "HDL file not found: $f"
    abs="$(abs_path "$f")"
    rel="${abs#"$RTL_ROOT"/src/hdl/}"
    [[ "$rel" != "$abs" && "$rel" =~ $PLAIN_PATTERN ]] ||
        die "HDL file outside src/hdl/import/ and src/hdl/ai/ (v_src, vhd_src) is not packaged: $f"
    [[ "$abs" != *"$NL"* ]] || die "HDL file name with a line break: $f"
    FILES="$FILES$abs$NL"
done

# The packaged top is a plain Verilog wrapper (DESIGN_RULES.md, Source
# Tree): HDL_FILES must hold a file named <HDL_TOP>.v.
case "$NL$FILES" in
    *"/$TOP.v$NL"*) ;;
    *) die "HDL_FILES holds no file $TOP.v of HDL_TOP: the packaged top is a plain Verilog wrapper. make ip NAME=$NAME CATEGORY=$CATEGORY KIND=$KIND STEP=wrapper generates ${NAME}_wrapper.v; then set HDL_TOP := ${NAME}_wrapper and add that file to HDL_FILES in the project Makefile." ;;
esac

# Headers of the IP (directly in its include/; hidden files are
# left out). The directory is below import/ or ai/ by its name, so
# it must be reached without a symbolic link.
HEADERS=""
INCLUDE_REL="src/hdl/$KIND/v_src/$CATEGORY/$NAME/include"
INCLUDE_DIR="$RTL_ROOT/$INCLUDE_REL"
if [[ -e "$INCLUDE_DIR" || -L "$INCLUDE_DIR" ]]; then
    plain_dir "$INCLUDE_DIR" ||
        die "The include directory of the IP is not a directory or is reached through a symbolic link: $INCLUDE_REL"
    while IFS= read -r h; do
        [[ -n "$h" ]] || continue
        [[ -f "$h" && ! -L "$h" ]] ||
            die "Header must be a regular file, not a symbolic link: ${h#"$RTL_ROOT"/}"
        HEADERS="$HEADERS$h$NL"
    done <<< "$(find "$INCLUDE_DIR" -maxdepth 1 ! -name '.*' \( -name '*.vh' -o -name '*.svh' \) | LC_ALL=C sort)"
fi

# Vivado copies every file into one directory of the package: of
# two files with one name only one would be left.
dup="$(printf '%s' "$FILES$HEADERS" | sed 's|.*/||' | LC_ALL=C sort | uniq -d | head -n 1)"
[[ -z "$dup" ]] ||
    die "Two packaged files have the name '$dup': the package holds design files and headers in one directory."

# Driver sources: no symbolic link on the way to them or below them.
FW_REL="src/fw/$KIND/$CATEGORY/$NAME"
FW_DIR="$RTL_ROOT/$FW_REL"
if [[ -e "$FW_DIR" || -L "$FW_DIR" ]]; then
    plain_dir "$FW_DIR" ||
        die "The driver directory of the IP is not a directory or is reached through a symbolic link: $FW_REL"
    if has_link "$FW_DIR/standalone" "$FW_DIR/common"; then
        die "Symbolic link below $FW_REL/standalone or $FW_REL/common: a package holds copies of regular files only."
    fi
else
    FW_DIR=""
fi
# The project's own packaging files are copied or sourced by path.
if has_link package; then
    die "Symbolic link below package/ of the project."
fi

mkdir -p "$REPORT_DIR"
# A run that fails leaves no summary and not the package it wrote.
# UNCHECKED: the package while its content is not checked yet; it
# is removed when the run fails, so that no file that must not be
# packaged stays in the build directory. NOTE: the file in which
# package_ip.tcl names the package before it writes there.
UNCHECKED=""
PKG_PATTERN='^vivado/build/[0-9]+_[0-9]+/[A-Za-z0-9][A-Za-z0-9-]*/package/$'
NOTE="$(mktemp "${TMPDIR:-/tmp}/rtl_package.XXXXXX")" || die "Cannot create a temporary file."
failed() {
    rm -f "$PROJECT_DIR/$SUMMARY" "$NOTE"
    if [[ -n "$UNCHECKED" ]]; then
        rm -rf "$PROJECT_DIR/$UNCHECKED"
        echo "[ERROR] The package was removed: $UNCHECKED" >&2
    fi
}
trap failed EXIT

# ============================================================
# Package: run Vivado
# ============================================================

export RTL_PKG_TOP="$TOP"
export RTL_PKG_FILES="$FILES"
export RTL_PKG_HEADERS="$HEADERS"
export RTL_PKG_FW_DIR="$FW_DIR"
export RTL_PKG_SUMMARY="$PROJECT_DIR/$SUMMARY"
# The name and version this script checked; package_ip.tcl stops
# when package/config.tcl gives it other values.
export RTL_PKG_IP_NAME="$IP_NAME"
export RTL_PKG_IP_VERSION="$IP_VERSION"
export RTL_PKG_OUT_NOTE="$NOTE"

echo "[INFO] Packaging $IP_NAME $IP_VERSION (kind $KIND, plain sources)"
status=0
"$SCRIPT_DIR/run_vivado.sh" -mode batch -notrace \
    -source "$RTL_ROOT/common/tcl/package_ip.tcl" \
    -tclargs "$PROJECT_DIR" "$NAME" || status=$?
noted="$(head -n 1 "$NOTE" 2>/dev/null || true)"
rm -f "$NOTE"
if [[ "$noted" =~ $PKG_PATTERN ]] && plain_dir "$PROJECT_DIR/${noted%/}"; then
    UNCHECKED="${noted%/}"
fi
if [[ "$status" != 0 ]]; then
    die "Packaging failed (Vivado exit $status)."
fi
if [[ ! -f "$SUMMARY" ]] || ! grep -qxF -- "- Integrity : PASS" "$SUMMARY"; then
    die "Packaging did not report a passed integrity check ($SUMMARY)."
fi
PACKAGE="$(summary_value Output)"
[[ "$PACKAGE" =~ $PKG_PATTERN ]] || die "$SUMMARY names no package."
if [[ -n "$noted" && "$noted" != "$PACKAGE" ]]; then
    # Neither directory was checked: the one of the summary goes
    # as well.
    if plain_dir "$PROJECT_DIR/${PACKAGE%/}"; then
        rm -rf "$PROJECT_DIR/${PACKAGE%/}"
    fi
    die "$SUMMARY does not name the package of this run."
fi
PACKAGE="${PACKAGE%/}"
if ! plain_dir "$PROJECT_DIR/$PACKAGE" || [[ ! -f "$PACKAGE/component.xml" ]]; then
    die "No package found: $PACKAGE/component.xml"
fi
UNCHECKED="$PACKAGE"
if has_link "$PACKAGE"; then
    die "Symbolic link in the package: $PACKAGE"
fi

# The package holds only what this script checked.
while IFS= read -r rel; do
    [[ -n "$rel" ]] || continue
    [[ "$rel" != *[[:space:]]* ]] || die "File name with white space in the package: $rel"
    f="$PACKAGE/$rel"
    case "$rel" in
        component.xml)
            ;;
        "xgui/$VER_DIR.tcl")
            # Generated, or the one of the project.
            if [[ -f "package/xgui/$VER_DIR.tcl" ]] && ! cmp -s -- "package/xgui/$VER_DIR.tcl" "$f"; then
                die "Unexpected file in the package (not the project's package/xgui/$VER_DIR.tcl): $rel"
            fi
            ;;
        bd/bd.tcl)
            if [[ ! -f package/bd/bd.tcl ]] || ! cmp -s -- package/bd/bd.tcl "$f"; then
                die "Unexpected file in the package (not the project's package/bd/bd.tcl): $rel"
            fi
            ;;
        src/*)
            # Equal to a design file or header of the checked lists.
            found=""
            while IFS= read -r src; do
                if [[ -n "$src" && "${src##*/}" == "${rel##*/}" ]] && cmp -s -- "$src" "$f"; then
                    found=1
                    break
                fi
            done <<< "$FILES$HEADERS"
            [[ -n "$found" ]] ||
                die "Unexpected file in the package (not a checked design file or header): $rel"
            ;;
        "drivers/$VER_DIR/data/"*|"drivers/$VER_DIR/src/"*)
            part="${rel#"drivers/$VER_DIR/"}"
            if [[ -n "$FW_DIR" && -f "$FW_DIR/standalone/$part" ]] &&
               cmp -s -- "$FW_DIR/standalone/$part" "$f"; then
                :
            elif [[ -n "$FW_DIR" && "$part" == "src/${NAME}_regs.h" ]] &&
                 cmp -s -- "$FW_DIR/common/${NAME}_regs.h" "$f"; then
                :
            else
                die "Unexpected file in the package (not a driver source): $rel"
            fi
            ;;
        *)
            die "Unexpected file in the package: $rel"
            ;;
    esac
done <<< "$(list_files "$PACKAGE")"
if [[ "$(list_files "$PACKAGE")" != "$(sed -n 's/^- \([^ ]*\)$/\1/p' "$SUMMARY" | LC_ALL=C sort)" ]]; then
    die "The package $PACKAGE does not hold the files that $SUMMARY lists."
fi
UNCHECKED=""
trap - EXIT
echo "[INFO] Package summary: $SUMMARY"

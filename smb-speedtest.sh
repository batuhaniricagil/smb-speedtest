#!/bin/bash

# SMB Network Speed Test Script
# Tests write/read speeds and latency to NAS via SMB

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_FILE="${SCRIPT_DIR}/smb-config.json"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
GRAY='\033[0;37m'
NC='\033[0m' # No Color
BOLD='\033[1m'

# Check if jq is installed
if ! command -v jq &> /dev/null; then
    echo -e "${RED}Error: jq is required but not installed.${NC}"
    echo "Install with: brew install jq"
    exit 1
fi

# Check if config file exists
if [[ ! -f "$CONFIG_FILE" ]]; then
    echo -e "${RED}Error: Config file not found at $CONFIG_FILE${NC}"
    exit 1
fi

# Parse JSON config
NAS_IP=$(jq -r '.nas.ip' "$CONFIG_FILE")
SHARE_NAME=$(jq -r '.nas.share_name' "$CONFIG_FILE")
USERNAME=$(jq -r '.nas.username' "$CONFIG_FILE")
PASSWORD=$(jq -r '.nas.password' "$CONFIG_FILE")
DOMAIN=$(jq -r '.nas.domain // "WORKGROUP"' "$CONFIG_FILE")

LARGE_FILE_SIZE=$(jq -r '.test_settings.large_file_size_mb // 1024' "$CONFIG_FILE")
SMALL_FILE_SIZE=$(jq -r '.test_settings.small_file_size_mb // 10' "$CONFIG_FILE")
SMALL_FILE_COUNT=$(jq -r '.test_settings.small_file_count // 100' "$CONFIG_FILE")
TEST_ITERATIONS=$(jq -r '.test_settings.test_iterations // 3' "$CONFIG_FILE")
MOUNT_POINT=$(jq -r '.test_settings.mount_point // "/tmp/smb-speedtest"' "$CONFIG_FILE")

# Help function
show_help() {
    cat << EOF
SMB Network Speed Test

Usage: $(basename "$0") [OPTIONS]

Options:
  -h, --help      Show this help message
  --v, --verbose  Enable verbose mode (detailed output)

Description:
  Tests SMB network transfer speeds to your NAS.
  Measures write/read speeds and latency using:
  - Large file sequential transfer (default: 1024MB)
  - Small files random I/O (default: 100 files × 10MB)

Configuration:
  Edit smb-config.json to change:
  - NAS IP, share name, credentials
  - Test file sizes and iteration count
  - Default verbosity and auto-close delay

Examples:
  ./smb-speedtest.sh          Run with clean UI (default)
  ./smb-speedtest.sh --v      Run with verbose output
  ./smb-speedtest.sh -h       Show this help

Report includes:
  - Latency (ping to NAS)
  - Large file write/read speeds
  - Small file write/read speeds
  - Overall performance rating
EOF
    exit 0
}

# Parse command line arguments
VERBOSE_FLAG=$(jq -r '.output.verbose // false' "$CONFIG_FILE")
for arg in "$@"; do
    case $arg in
        -h|--help)
            show_help
            ;;
        --v|--verbose)
            VERBOSE_FLAG="true"
            shift
            ;;
    esac
done

VERBOSE="$VERBOSE_FLAG"
SHOW_PROGRESS=$(jq -r '.output.show_progress // true' "$CONFIG_FILE")
AUTO_CLOSE_DELAY=$(jq -r '.output.auto_close_delay_seconds // 5' "$CONFIG_FILE")

# Test directory (under Temp subfolder to keep things organized)
TEST_DIR="${MOUNT_POINT}/Temp/speedtest_$$"

# Results storage
declare -a WRITE_LARGE_SPEEDS
declare -a READ_LARGE_SPEEDS
declare -a WRITE_SMALL_SPEEDS
declare -a READ_SMALL_SPEEDS
declare -a LATENCIES

# Timing tracking for ETA calculation
TEST_START_TIME=""
CURRENT_PHASE_START=""

print_header() {
    if [[ "$VERBOSE" == "true" ]]; then
        clear
        echo -e "${BOLD}${CYAN}╔══════════════════════════════════════════════════════════════╗${NC}"
        echo -e "${BOLD}${CYAN}║              SMB Network Speed Test to NAS                   ║${NC}"
        echo -e "${BOLD}${CYAN}╚══════════════════════════════════════════════════════════════╝${NC}"
        echo ""
        echo -e "${BLUE}NAS IP:${NC}        $NAS_IP"
        echo -e "${BLUE}Share:${NC}         $SHARE_NAME"
        echo -e "${BLUE}User:${NC}          $USERNAME"
        echo -e "${BLUE}Test Location:${NC} $TEST_DIR"
        echo ""
        echo -e "${YELLOW}Test Configuration:${NC}"
        echo -e "  • Large file: ${LARGE_FILE_SIZE}MB (×${TEST_ITERATIONS})"
        echo -e "  • Small files: ${SMALL_FILE_COUNT} files @ ${SMALL_FILE_SIZE}MB each (×${TEST_ITERATIONS})"
        echo ""
        echo -e "${BOLD}═══════════════════════════════════════════════════════════════${NC}"
        echo ""
    else
        # Clean UI mode - minimal header
        clear
        echo ""
        echo -e "${BOLD}${CYAN}  SMB Speed Test → ${NAS_IP}${NC}"
        echo ""
    fi
}

print_section() {
    if [[ "$VERBOSE" == "true" ]]; then
        echo -e "${BOLD}${CYAN}▶ $1${NC}"
        echo ""
    fi
}

# Progress bar drawing function
# Usage: draw_progress_bar current total width
# If width is 0, use default terminal width
draw_progress_bar() {
    local current=$1
    local total=$2
    local width=${3:-50}
    local percentage=$((100 * current / total))
    local filled=$((width * current / total))
    local empty=$((width - filled))
    
    printf "${CYAN}[${GREEN}"
    printf "%0.s█" $(seq 1 $filled 2>/dev/null) || printf "%0.s=" $(seq 1 $filled)
    printf "${GRAY}"
    printf "%0.s░" $(seq 1 $empty 2>/dev/null) || printf "%0.s-" $(seq 1 $empty)
    printf "${CYAN}]${NC} ${YELLOW}%3d%%${NC}" "$percentage"
}

# Format seconds to mm:ss
format_time() {
    local total_seconds=$1
    local mins=$((total_seconds / 60))
    local secs=$((total_seconds % 60))
    printf "%02d:%02d" "$mins" "$secs"
}

# Show overall test progress - clean UI for non-verbose mode
# Phases: 1=Latency, 2=Large Write, 3=Large Read, 4=Small Write, 5=Small Read, 6=Results
show_overall_progress() {
    local current_phase=$1
    local total_phases=6
    
    # Initialize start time on first call
    if [[ -z "$TEST_START_TIME" ]]; then
        TEST_START_TIME=$(date +%s)
    fi
    
    if [[ "$VERBOSE" == "false" ]]; then
        # Clean UI - single line progress
        local phase_names=("Testing latency..." "Writing large files..." "Reading large files..." "Writing small files..." "Reading small files..." "Generating report...")
        local overall_pct=$((current_phase * 100 / total_phases))
        
        # Calculate elapsed and remaining time
        local current_time=$(date +%s)
        local elapsed=$((current_time - TEST_START_TIME))
        local remaining=0
        if ((current_phase > 0 && overall_pct > 0)); then
            local total_estimated=$((elapsed * 100 / overall_pct))
            remaining=$((total_estimated - elapsed))
        fi
        
        printf "\r  ${CYAN}[${GREEN}"
        local filled=$((30 * current_phase / total_phases))
        local i
        for ((i=0; i<filled; i++)); do printf "█"; done
        printf "${GRAY}"
        for ((i=filled; i<30; i++)); do printf "░"; done
        printf "${CYAN}]${NC} ${YELLOW}%d%%${NC} ${GRAY}%s${NC}" "$overall_pct" "${phase_names[$((current_phase-1))]}"
        
        # Print ETA below progress bar
        if [[ "$current_phase" -lt "$total_phases" ]]; then
            printf "\n      ${GRAY}⏱  %s elapsed | ~%s remaining${NC}                    \033[1A\r" "$(format_time $elapsed)" "$(format_time $remaining)"
        else
            printf "\n      ${GREEN}✓ Completed in %s${NC}                              \n\n" "$(format_time $elapsed)"
        fi
    else
        # Verbose mode
        local phase_names=("Latency Test" "Large File Write" "Large File Read" "Small Files Write" "Small Files Read" "Results")
        local current_time=$(date +%s)
        local elapsed=$((current_time - TEST_START_TIME))
        printf "\n${BOLD}${BLUE}Overall Progress:${NC} Phase %d/%d - %s | ${GRAY}Time: %s${NC}\n" "$current_phase" "$total_phases" "${phase_names[$((current_phase-1))]}" "$(format_time $elapsed)"
        draw_progress_bar "$current_phase" "$total_phases" 40
        printf "\n\n"
    fi
}

# Show operation progress within a phase - only in verbose mode
show_operation_progress() {
    if [[ "$VERBOSE" == "true" ]]; then
        local current=$1
        local total=$2
        local label=$3
        
        printf "${GRAY}%s ${NC}" "$label"
        draw_progress_bar "$current" "$total" 30
        printf "\r"
    fi
}

# Clear current line (for use after progress bar)
clear_line() {
    printf "\r\033[K"
}

cleanup() {
    # Remove test directory and all its contents (under mount point)
    if [[ -d "$TEST_DIR" ]]; then
        rm -rf "$TEST_DIR" 2>/dev/null || true
    fi
    
    # Remove any other temp files under mount point (safety cleanup)
    if [[ -d "$MOUNT_POINT" ]] && mount | grep -q "$MOUNT_POINT"; then
        # Find and remove any speedtest_* directories under mount point
        find "$MOUNT_POINT" -maxdepth 2 -name "speedtest_*" -type d -exec rm -rf {} + 2>/dev/null || true
    fi
    
    # Remove temp local files
    if [[ -f "/tmp/smb_test_temp_$$.bin" ]]; then
        rm -f "/tmp/smb_test_temp_$$.bin" 2>/dev/null || true
    fi
    
    # Unmount but preserve the mount point directory
    if mount | grep -q "$MOUNT_POINT"; then
        umount "$MOUNT_POINT" 2>/dev/null || diskutil unmount force "$MOUNT_POINT" 2>/dev/null || true
    fi
    
    # Note: We intentionally do NOT remove the MOUNT_POINT directory itself
    # as requested by the user
}

mount_share() {
    mkdir -p "$MOUNT_POINT"
    
    local mount_url="//${USERNAME}:${PASSWORD}@${NAS_IP}/${SHARE_NAME}"
    
    if mount | grep -q "$MOUNT_POINT"; then
        umount "$MOUNT_POINT" 2>/dev/null || true
    fi
    
    if ! mount_smbfs "$mount_url" "$MOUNT_POINT" 2>/dev/null; then
        echo -e "${RED}Failed to mount SMB share${NC}"
        exit 1
    fi
    
    mkdir -p "$TEST_DIR"
}

calculate_speed() {
    local size_mb=$1
    local seconds=$2
    if (( $(echo "$seconds > 0" | bc -l) )); then
        echo "scale=2; $size_mb / $seconds" | bc
    else
        echo "0"
    fi
}

test_latency() {
    print_section "Testing Latency (Ping)"
    
    local total_latency=0
    local count=0
    
    for ((i=1; i<=10; i++)); do
        local latency=$(ping -c 1 -W 2 "$NAS_IP" 2>/dev/null | grep "time=" | sed -n 's/.*time=\([0-9.]*\) ms.*/\1/p')
        if [[ -n "$latency" ]]; then
            total_latency=$(echo "$total_latency + $latency" | bc)
            ((count++))
            if [[ "$VERBOSE" == "true" ]]; then
                printf "  Ping %d/10: %.2f ms\n" "$i" "$latency"
            fi
        else
            if [[ "$VERBOSE" == "true" ]]; then
                printf "  Ping %d/10: timeout\n" "$i"
            fi
        fi
    done
    
    if ((count > 0)); then
        local avg_latency=$(echo "scale=2; $total_latency / $count" | bc)
        LATENCIES+=($avg_latency)
        if [[ "$VERBOSE" == "true" ]]; then
            echo -e "  ${GREEN}Average Latency: ${avg_latency} ms${NC}"
            echo ""
        fi
    else
        LATENCIES+=("9999")
        if [[ "$VERBOSE" == "true" ]]; then
            echo -e "  ${RED}No ping responses received${NC}"
            echo ""
        fi
    fi
}

test_large_file_write() {
    local iteration=$1
    local file_suffix="_iter${iteration}"
    local test_file="${TEST_DIR}/large_test${file_suffix}.bin"
    
    if [[ "$VERBOSE" == "true" ]]; then
        clear_line
    fi
    local start_time=$(date +%s.%N)
    
    dd if=/dev/zero of="$test_file" bs=1m count="$LARGE_FILE_SIZE" 2>/dev/null
    sync
    
    local end_time=$(date +%s.%N)
    local duration=$(echo "$end_time - $start_time" | bc)
    local speed=$(calculate_speed "$LARGE_FILE_SIZE" "$duration")
    
    WRITE_LARGE_SPEEDS+=($speed)
    
    if [[ "$VERBOSE" == "true" ]]; then
        printf "  ${GREEN}%.2f MB/s${NC} (${YELLOW}%.2fs${NC})\n" "$speed" "$duration"
    fi
}

test_large_file_read() {
    local iteration=$1
    local file_suffix="_iter${iteration}"
    local test_file="${TEST_DIR}/large_test${file_suffix}.bin"
    
    if [[ "$VERBOSE" == "true" ]]; then
        clear_line
    fi
    
    # Clear macOS read cache (requires sudo, may not work without)
    if [[ -f /usr/bin/purge ]]; then
        purge 2>/dev/null || true
    fi
    
    local start_time=$(date +%s.%N)
    
    dd if="$test_file" of=/dev/null bs=1m 2>/dev/null
    
    local end_time=$(date +%s.%N)
    local duration=$(echo "$end_time - $start_time" | bc)
    local speed=$(calculate_speed "$LARGE_FILE_SIZE" "$duration")
    
    READ_LARGE_SPEEDS+=($speed)
    
    if [[ "$VERBOSE" == "true" ]]; then
        printf "  ${GREEN}%.2f MB/s${NC} (${YELLOW}%.2fs${NC})\n" "$speed" "$duration"
    fi
    
    # Remove file after reading to free space
    rm -f "$test_file" 2>/dev/null || true
}

test_small_files_write() {
    local iteration=$1
    local total_mb=$((SMALL_FILE_SIZE * SMALL_FILE_COUNT))
    local dir_suffix="iter${iteration}"
    local test_dir="${TEST_DIR}/small_files_${dir_suffix}"
    
    mkdir -p "$test_dir"
    
    if [[ "$VERBOSE" == "true" ]]; then
        clear_line
    fi
    local start_time=$(date +%s.%N)
    local i
    for ((i=1; i<=SMALL_FILE_COUNT; i++)); do
        dd if=/dev/zero of="${test_dir}/file_${i}.bin" bs=1m count="$SMALL_FILE_SIZE" 2>/dev/null
    done
    sync
    
    local end_time=$(date +%s.%N)
    local duration=$(echo "$end_time - $start_time" | bc)
    local speed=$(calculate_speed "$total_mb" "$duration")
    
    WRITE_SMALL_SPEEDS+=($speed)
    
    if [[ "$VERBOSE" == "true" ]]; then
        printf "  ${GREEN}%.2f MB/s${NC} (${YELLOW}%.2fs${NC})\n" "$speed" "$duration"
    fi
}

test_small_files_read() {
    local iteration=$1
    local total_mb=$((SMALL_FILE_SIZE * SMALL_FILE_COUNT))
    local dir_suffix="iter${iteration}"
    local test_dir="${TEST_DIR}/small_files_${dir_suffix}"
    
    if [[ "$VERBOSE" == "true" ]]; then
        clear_line
    fi
    
    # Clear cache (requires sudo, may not work without)
    if [[ -f /usr/bin/purge ]]; then
        purge 2>/dev/null || true
    fi
    
    local start_time=$(date +%s.%N)
    local i
    for ((i=1; i<=SMALL_FILE_COUNT; i++)); do
        dd if="${test_dir}/file_${i}.bin" of=/dev/null bs=1m 2>/dev/null
    done
    
    local end_time=$(date +%s.%N)
    local duration=$(echo "$end_time - $start_time" | bc)
    local speed=$(calculate_speed "$total_mb" "$duration")
    
    READ_SMALL_SPEEDS+=($speed)
    
    if [[ "$VERBOSE" == "true" ]]; then
        printf "  ${GREEN}%.2f MB/s${NC} (${YELLOW}%.2fs${NC})\n" "$speed" "$duration"
    fi
    
    # Clean up small files directory immediately after reading to save space
    rm -rf "$test_dir" 2>/dev/null || true
}

calculate_average() {
    local arr=($@)
    local sum=0
    local count=${#arr[@]}
    
    if ((count == 0)); then
        echo "0"
        return
    fi
    
    for val in "${arr[@]}"; do
        sum=$(echo "$sum + $val" | bc)
    done
    
    echo "scale=2; $sum / $count" | bc
}

print_results() {
    local avg_write_large=$(calculate_average "${WRITE_LARGE_SPEEDS[@]}")
    local avg_read_large=$(calculate_average "${READ_LARGE_SPEEDS[@]}")
    local avg_write_small=$(calculate_average "${WRITE_SMALL_SPEEDS[@]}")
    local avg_read_small=$(calculate_average "${READ_SMALL_SPEEDS[@]}")
    local avg_latency=$(calculate_average "${LATENCIES[@]}")
    
    # Calculate overall averages
    local overall_write=$(echo "scale=2; ($avg_write_large + $avg_write_small) / 2" | bc)
    local overall_read=$(echo "scale=2; ($avg_read_large + $avg_read_small) / 2" | bc)
    local overall=$(echo "scale=2; ($overall_write + $overall_read) / 2" | bc)
    
    # Clear screen for clean report
    clear
    echo ""
    echo -e "${BOLD}${CYAN}╔══════════════════════════════════════════════════════════════╗${NC}"
    echo -e "${BOLD}${CYAN}║                    SMB SPEED TEST REPORT                     ║${NC}"
    echo -e "${BOLD}${CYAN}╚══════════════════════════════════════════════════════════════╝${NC}"
    echo ""
    
    # Key Metrics Table
    echo -e "${BOLD}  Network:${NC} ${NAS_IP} → ${SHARE_NAME}"
    echo ""
    
    echo -e "${BOLD}  LATENCY${NC}"
    if (( $(echo "$avg_latency < 100" | bc -l) )); then
        echo -e "    ${GREEN}${avg_latency} ms${NC}"
    else
        echo -e "    ${RED}${avg_latency} ms${NC} (unreachable)"
    fi
    echo ""
    
    echo -e "${BOLD}  WRITE SPEEDS${NC}"
    echo -e "    Large files (${LARGE_FILE_SIZE}MB): ${GREEN}${avg_write_large} MB/s${NC}"
    echo -e "    Small files (${SMALL_FILE_COUNT}×${SMALL_FILE_SIZE}MB): ${YELLOW}${avg_write_small} MB/s${NC}"
    echo -e "    Average: ${BOLD}${overall_write} MB/s${NC}"
    echo ""
    
    echo -e "${BOLD}  READ SPEEDS${NC}"
    echo -e "    Large files (${LARGE_FILE_SIZE}MB): ${GREEN}${avg_read_large} MB/s${NC}"
    echo -e "    Small files (${SMALL_FILE_COUNT}×${SMALL_FILE_SIZE}MB): ${YELLOW}${avg_read_small} MB/s${NC}"
    echo -e "    Average: ${BOLD}${overall_read} MB/s${NC}"
    echo ""
    
    # Rating
    echo -e "${BOLD}  OVERALL RATING${NC}"
    if (( $(echo "$overall >= 100" | bc -l) )); then
        echo -e "    ${GREEN}${BOLD}EXCELLENT${NC} ${GREEN}(${overall} MB/s)${NC} 🔥"
    elif (( $(echo "$overall >= 50" | bc -l) )); then
        echo -e "    ${GREEN}${BOLD}GOOD${NC} ${GREEN}(${overall} MB/s)${NC} ✓"
    elif (( $(echo "$overall >= 20" | bc -l) )); then
        echo -e "    ${YELLOW}${BOLD}FAIR${NC} ${YELLOW}(${overall} MB/s)${NC} ~"
    else
        echo -e "    ${RED}${BOLD}SLOW${NC} ${RED}(${overall} MB/s)${NC} ⚠"
    fi
    
    # Cache warning (only if significant)
    if (( $(echo "$avg_read_large > 500" | bc -l) )); then
        echo ""
        echo -e "${GRAY}  Note: Large file read speeds include macOS cache effects.${NC}"
        echo -e "${GRAY}        Write speeds reflect actual network performance.${NC}"
    fi
    
    echo ""
    echo -e "${BOLD}${CYAN}══════════════════════════════════════════════════════════════${NC}"
    echo ""
    
    # Save results to JSON file
    save_results_json "$avg_latency" "$avg_write_large" "$avg_read_large" "$avg_write_small" "$avg_read_small" "$overall_write" "$overall_read" "$overall"
}

# Save results as JSON file with timestamp
save_results_json() {
    local latency=$1
    local write_large=$2
    local read_large=$3
    local write_small=$4
    local read_small=$5
    local overall_write=$6
    local overall_read=$7
    local overall=$8
    
    # Create records directory
    local records_dir="${SCRIPT_DIR}/speedtestRecords"
    mkdir -p "$records_dir"
    
    # Generate timestamp
    local timestamp=$(date +"%Y%m%d_%H%M%S")
    local json_file="${records_dir}/speedtest_${timestamp}.json"
    
    # Calculate rating
    local rating="SLOW"
    if (( $(echo "$overall >= 100" | bc -l) )); then
        rating="EXCELLENT"
    elif (( $(echo "$overall >= 50" | bc -l) )); then
        rating="GOOD"
    elif (( $(echo "$overall >= 20" | bc -l) )); then
        rating="FAIR"
    fi
    
    # Build JSON
    cat > "$json_file" << EOF
{
  "timestamp": "$(date -u +"%Y-%m-%dT%H:%M:%SZ")",
  "nas": {
    "ip": "${NAS_IP}",
    "share": "${SHARE_NAME}"
  },
  "latency": {
    "ms": ${latency}
  },
  "write_speeds": {
    "large_files_mb": ${write_large},
    "small_files_mb": ${write_small},
    "average_mb": ${overall_write}
  },
  "read_speeds": {
    "large_files_mb": ${read_large},
    "small_files_mb": ${read_small},
    "average_mb": ${overall_read}
  },
  "overall": {
    "speed_mb": ${overall},
    "rating": "${rating}"
  },
  "test_config": {
    "large_file_size_mb": ${LARGE_FILE_SIZE},
    "small_file_size_mb": ${SMALL_FILE_SIZE},
    "small_file_count": ${SMALL_FILE_COUNT},
    "iterations": ${TEST_ITERATIONS}
  }
}
EOF
    
    echo -e "${GRAY}  Results saved to: ${json_file}${NC}"
    echo ""
}

main() {
    trap cleanup EXIT
    
    print_header
    
    if [[ "$VERBOSE" == "true" ]]; then
        echo -e "${YELLOW}Mounting SMB share...${NC}"
    fi
    mount_share
    if [[ "$VERBOSE" == "true" ]]; then
        echo -e "${GREEN}Connected to //${NAS_IP}/${SHARE_NAME}${NC}"
        echo ""
    fi
    
    # Phase 1: Latency test
    show_overall_progress 1
    test_latency
    
    # Phase 2: Large file write
    show_overall_progress 2
    print_section "Large File Write Test (${LARGE_FILE_SIZE}MB Sequential)"
    for ((i=1; i<=TEST_ITERATIONS; i++)); do
        show_operation_progress $i $TEST_ITERATIONS "Write iteration"
        test_large_file_write $i
    done
    [[ "$VERBOSE" == "true" ]] && printf "\n\n"
    
    # Phase 3: Large file read
    show_overall_progress 3
    print_section "Large File Read Test (${LARGE_FILE_SIZE}MB Sequential)"
    for ((i=1; i<=TEST_ITERATIONS; i++)); do
        show_operation_progress $i $TEST_ITERATIONS "Read iteration"
        test_large_file_read $i
    done
    [[ "$VERBOSE" == "true" ]] && printf "\n\n"
    
    # Phase 4: Small files write
    show_overall_progress 4
    print_section "Small Files Write Test (${SMALL_FILE_COUNT} files @ ${SMALL_FILE_SIZE}MB)"
    for ((i=1; i<=TEST_ITERATIONS; i++)); do
        show_operation_progress $i $TEST_ITERATIONS "Write batch"
        test_small_files_write $i
    done
    [[ "$VERBOSE" == "true" ]] && printf "\n\n"
    
    # Phase 5: Small files read
    show_overall_progress 5
    print_section "Small Files Read Test (${SMALL_FILE_COUNT} files @ ${SMALL_FILE_SIZE}MB)"
    for ((i=1; i<=TEST_ITERATIONS; i++)); do
        show_operation_progress $i $TEST_ITERATIONS "Read batch"
        test_small_files_read $i
    done
    [[ "$VERBOSE" == "true" ]] && printf "\n\n"
    
    # Phase 6: Results
    show_overall_progress 6
    print_results
    
    # Auto-close countdown
    if ((AUTO_CLOSE_DELAY > 0)); then
        if [[ "$VERBOSE" == "true" ]]; then
            echo -e "${CYAN}Closing in ${AUTO_CLOSE_DELAY} seconds...${NC}"
        fi
        sleep "$AUTO_CLOSE_DELAY"
    fi
}

main "$@"

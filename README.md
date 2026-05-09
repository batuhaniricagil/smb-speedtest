# SMB Speed Test

A bash script to measure SMB network file transfer speeds to your NAS. Tests both sequential (large file) and random (small files) I/O performance with live progress tracking.

## Features

- **Live Progress Bar** - Real-time progress with elapsed/remaining time estimates
- **Dual Test Modes** - Tests both large file sequential transfers and small file random I/O
- **Clean & Verbose Modes** - Clean UI by default, detailed output with `--v`
- **JSON Output** - Saves timestamped results to `speedtestRecords/` folder
- **Auto Cleanup** - Removes test files after completion, preserves mount point
- **Cross-Platform** - Designed for macOS (uses `mount_smbfs`), adaptable for Linux

## Requirements

- macOS (or Linux with SMB mount capability)
- `jq` - JSON parsing
- `bc` - Calculations
- SMB access to your NAS

Install dependencies on macOS:
```bash
brew install jq bc
```

## Quick Start

1. **Configure your NAS** in `smb-config.json`:
```json
{
  "nas": {
    "ip": "192.168.1.100",
    "share_name": "MyShare",
    "username": "myuser",
    "password": "mypassword",
    "domain": "WORKGROUP"
  }
}
```

2. **Run the test**:
```bash
./smb-speedtest.sh
```

3. **View results** - Console shows summary, JSON saved to `speedtestRecords/`

## Usage

```bash
# Clean UI mode (default)
./smb-speedtest.sh

# Verbose mode with detailed output
./smb-speedtest.sh --v

# Show help
./smb-speedtest.sh -h
```

## Configuration

Edit `smb-config.json` to customize:

| Setting | Default | Description |
|---------|---------|-------------|
| `large_file_size_mb` | 1024 | Size of large test file (MB) |
| `small_file_size_mb` | 10 | Size of each small test file (MB) |
| `small_file_count` | 100 | Number of small files to create |
| `test_iterations` | 3 | Number of test repetitions |
| `mount_point` | `/tmp/smb-speedtest` | Local mount path |
| `verbose` | false | Default verbosity |
| `auto_close_delay_seconds` | 5 | Seconds to show results before exit |

## Output

### Console Report
```
  SMB Speed Test → 192.168.1.100

  [██████████████████████████████] 100% Generating report...
      ✓ Completed in 02:34

╔══════════════════════════════════════════════════════════════╗
║                    SMB SPEED TEST REPORT                     ║
╚══════════════════════════════════════════════════════════════╝

  Network: 192.168.1.100 → MyShare

  LATENCY
    2.45 ms

  WRITE SPEEDS
    Large files (1024MB): 95.43 MB/s
    Small files (100×10MB): 41.70 MB/s
    Average: 68.56 MB/s

  READ SPEEDS
    Large files (1024MB): 50.89 MB/s
    Small files (100×10MB): 55.83 MB/s
    Average: 53.36 MB/s

  OVERALL RATING
    GOOD (60.96 MB/s) ✓
```

### JSON Output
Results are saved to `speedtestRecords/speedtest_YYYYMMDD_HHMMSS.json`:

```json
{
  "timestamp": "2026-05-09T14:06:24Z",
  "nas": { "ip": "192.168.1.100", "share": "MyShare" },
  "latency": { "ms": 2.45 },
  "write_speeds": {
    "large_files_mb": 95.43,
    "small_files_mb": 41.70,
    "average_mb": 68.56
  },
  "read_speeds": {
    "large_files_mb": 50.89,
    "small_files_mb": 55.83,
    "average_mb": 53.36
  },
  "overall": {
    "speed_mb": 60.96,
    "rating": "GOOD"
  },
  "test_config": {
    "large_file_size_mb": 1024,
    "small_file_size_mb": 10,
    "small_file_count": 100,
    "iterations": 3
  }
}
```

## How It Works

1. **Mounts SMB share** to temporary mount point
2. **Latency test** - Pings the NAS 10 times
3. **Large file test** - Writes/reads 1GB file sequentially (3 iterations)
4. **Small files test** - Writes/reads 100×10MB files (3 iterations)
5. **Cleans up** - Removes test files, unmounts share
6. **Generates report** - Console + JSON output

## Security Notes

- Credentials are stored in plain text in `smb-config.json` (standard for SMB)
- Password is passed via environment to `mount_smbfs` (not logged)
- Test files are created in isolated subdirectory and cleaned up
- Mount point is unmounted after test but directory is preserved

## Troubleshooting

**"Failed to mount SMB share"**
- Verify NAS IP and share name with: `smbutil view //NAS_IP`
- Check username/password
- Ensure SMB is enabled on NAS

**"No ping responses received"**
- NAS may block ICMP pings
- Speed tests will still work

**Very high read speeds**
- macOS caches file reads
- Write speeds are more indicative of network performance

## License

MIT License - See [LICENSE](LICENSE) file

## Contributing

Pull requests welcome! Please maintain backward compatibility with existing JSON config format.

## Acknowledgments

Created for testing NAS performance in home lab environments.

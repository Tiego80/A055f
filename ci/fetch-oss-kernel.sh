#!/bin/bash
# Fetch the OFFICIAL Samsung OSS kernel source for SM-A055F build A055FXXS5CXF4.
# Package: SM-A055F_14_Opensource_A055FXXS5CXF4_A055MUBS5CXF8_A055FXXS5CXG1_A055MUBS5CXG1.zip
#
# Strategies (in order):
#   A. OSS_ZIP_URL env (from workflow_dispatch input or repo variable) - direct URL
#   B. Scripted download from opensource.samsung.com (known endpoint pattern)
#   C. GitHub Release asset: Kernel-A055FXXS5CXF4.tar.gz (user-uploaded Kernel tree only)
# If none works: write exact upload instructions to the step summary and skip.
#
# Output: kernel-src/<tree>  +  kernel-src/SOURCE-INFO.txt
# Sets output "has_source=true|false" for the workflow.
set -uo pipefail

cd "$(dirname "$0")/.."
PKG="SM-A055F_14_Opensource_A055FXXS5CXF4_A055MUBS5CXF8_A055FXXS5CXG1_A055MUBS5CXG1.zip"
mkdir -p dl kernel-src

say() { echo "[fetch] $*"; }
fail_instructions() {
  cat >> "${GITHUB_STEP_SUMMARY:-/dev/null}" <<'EOF'
## ⚠️ Samsung OSS download blocked - action needed

The official zip could not be downloaded automatically (Samsung hides links behind
JS/cookies). **Do NOT upload the full multi-GB zip.** Pick ONE of these:

1. **Release asset (preferred):** from inside the official zip, extract only the
   kernel tree archive (`Kernel.tar.gz` / `kernel.tar.7z` - a few hundred MB) and
   upload it as a release asset named exactly:
   **`Kernel-A055FXXS5CXF4.tar.gz`** (`.tar.7z` also accepted) on this repo's
   Releases page. Then re-run this workflow.

2. **Direct URL:** start the download in your browser on opensource.samsung.com,
   right-click the download in the browser's download list → "Copy link", then
   Actions → "A055f Samsung OSS cam-test" → Run workflow → paste it into
   `oss_zip_url`. (Signed links expire - run the workflow soon after copying.)
EOF
  say "NO SOURCE AVAILABLE - see step summary for upload instructions"
  echo "has_source=false" >> "$GITHUB_OUTPUT"
  exit 0
}

# ---- extract kernel tree from a zip or tarball ---------------------------
extract_tree() {
  local src="$1"          # zip or tar.gz/tar.7z file
  local work=dl/extract
  rm -rf "$work"; mkdir -p "$work"

  case "$src" in
    *.zip)
      say "zip members:"; unzip -l "$src" | grep -iE 'kernel|\.tar\.' | head -20 || true
      local member
      member=$(unzip -l "$src" | awk '{print $NF}' | grep -iE '(^|/)[a-z0-9_]*kernel[a-z0-9_]*\.tar\.(gz|7z)$' | head -1)
      [ -n "$member" ] || member=$(unzip -l "$src" | awk '{print $NF}' | grep -iE '\.tar\.(gz|7z)$' | head -1)
      [ -n "$member" ] || { say "no tar member found in zip"; return 1; }
      say "extracting member: $member"
      unzip -j -o "$src" "$member" -d "$work"
      src="$work/$(basename "$member")"
      ;;
  esac

  case "$src" in
    *.tar.gz|*.tgz)  tar -xzf "$src" -C "$work" ;;
    *.tar.7z)        7z x -y -o"$work" "$src" >/dev/null; local t; t=$(find "$work" -maxdepth 1 -name '*.tar' | head -1); tar -xf "$t" -C "$work"; rm -f "$t" ;;
    *.tar)           tar -xf "$src" -C "$work" ;;
    *)               say "unknown archive type: $src"; return 1 ;;
  esac

  # locate kernel tree root: dir containing arch/arm64/Makefile
  local root
  root=$(find "$work" -maxdepth 5 -path '*/arch/arm64/Makefile' | head -1 | xargs -r dirname | xargs -r dirname)
  [ -n "$root" ] && [ -f "$root/Makefile" ] || { say "kernel tree root not found"; return 1; }
  rm -rf kernel-src/tree
  mv "$root" kernel-src/tree
  rm -rf "$work"
  say "kernel tree at kernel-src/tree ($(find kernel-src/tree -type f | wc -l) files)"
  return 0
}

SHA="unknown"; VIA=""

# ---- strategy A: direct URL ---------------------------------------------
if [ -n "${OSS_ZIP_URL:-}" ]; then
  say "strategy A: direct URL"
  if curl -L --fail --retry 2 --connect-timeout 20 -m 1800 \
       -A "Mozilla/5.0 (X11; Linux x86_64)" \
       -e "https://opensource.samsung.com/" \
       -o dl/oss.bin "$OSS_ZIP_URL"; then
    if [ "$(head -c2 dl/oss.bin)" = "PK" ] || [ "$(head -c2 dl/oss.bin | xxd -p)" = "1f8b" ]; then
      VIA="direct URL (workflow input)"
      extract_tree dl/oss.bin && SHA=$(sha256sum dl/oss.bin | cut -d' ' -f1) || VIA=""
    fi
  fi
  rm -f dl/oss.bin
fi

# ---- strategy B: scripted opensource.samsung.com download ----------------
if [ -z "$VIA" ]; then
  say "strategy B: scripted download from opensource.samsung.com (best effort)"
  if python3 - <<'PYEOF'
import re, sys, urllib.request, urllib.parse, http.cookiejar

UA = {"User-Agent": "Mozilla/5.0 (X11; Linux x86_64; rv:120.0) Gecko/20100101 Firefox/120.0"}
cj = http.cookiejar.CookieJar()
op = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(cj))
op.addheaders = list(UA.items())

try:
    page = op.open("https://opensource.samsung.com/uploadSearch?searchValue=SM-A055F", timeout=30).read().decode("utf-8", "replace")
except Exception as e:
    print("search page failed:", e); sys.exit(1)

# find the row/ids belonging to the wanted package
pkg = "A055FXXS5CXF4"
idx = page.find(pkg)
if idx < 0:
    print("package not listed on search page"); sys.exit(1)
window = page[max(0, idx-8000): idx+8000]
ids = dict(re.findall(r'id=[\'"]([\w\-.]+)[\'"][^>]*value=[\'"]([^\'"]+)[\'"]', window))
ids.update(dict(re.findall(r'name=[\'"]([\w\-.]+)[\'"][^>]*value=[\'"]([^\'"]+)[\'"]', window)))
attach = None
for k, v in ids.items():
    if "attach" in k.lower() and v:
        attach = v; break
if not attach:
    m = re.search(r'(?:attach[_\-]?id)["\'\s:=]+([A-Za-z0-9_\-]+)', window, re.I)
    attach = m.group(1) if m else None
if not attach:
    print("no attach id found (site likely requires interactive JS)"); sys.exit(1)
print("attach id:", attach)

csrf = None
try:
    modal = op.open("https://opensource.samsung.com/reception/receptionSub.do?method=modal", timeout=30).read().decode("utf-8", "replace")
    m = re.search(r'id=[\'"]_csrf[\'"][^>]*value=[\'"]([^\'"]+)[\'"]', modal)
    csrf = m.group(1) if m else None
except Exception as e:
    print("modal failed:", e)
print("csrf:", bool(csrf))

data = {
    "attach_id": attach, "down_purpose": "EVU", "down_purpose_memo": "",
    "searchValue": "SM-A055F", "page": "1", "countPerPage": "15", "countPerBlock": "15",
}
if csrf:
    data["_csrf"] = csrf
    data["returnValue"] = "Y,EVU,," + csrf

for url in ("https://opensource.samsung.com/reception/receptionSub.do?method=downLoad",
            "https://opensource.samsung.com/uploadSearch?method=downLoad"):
    try:
        req = urllib.request.Request(url, data=urllib.parse.urlencode(data).encode(),
                                     headers={**UA, "Referer": "https://opensource.samsung.com/uploadSearch?searchValue=SM-A055F",
                                              "Content-Type": "application/x-www-form-urlencoded"})
        resp = op.open(req, timeout=600)
        head = resp.read(4)
        if head[:2] == b"PK" or head[:2] == b"\x1f\x8b":
            with open("dl/oss.bin", "wb") as f:
                f.write(head)
                while True:
                    chunk = resp.read(1 << 20)
                    if not chunk: break
                    f.write(chunk)
            print("downloaded OK from", url); sys.exit(0)
        print("non-archive response from", url)
    except Exception as e:
        print("endpoint failed:", url, e)
sys.exit(1)
PYEOF
  then
    VIA="scripted download from opensource.samsung.com"
    extract_tree dl/oss.bin && SHA=$(sha256sum dl/oss.bin | cut -d' ' -f1) || VIA=""
    rm -f dl/oss.bin
  else
    say "scripted download failed"
  fi
fi

# ---- strategy C: user-uploaded Release asset -----------------------------
if [ -z "$VIA" ]; then
  say "strategy C: GitHub Release asset (Kernel-A055FXXS5CXF4.tar.gz)"
  if gh release download -R "${GITHUB_REPOSITORY:-Tiego80/A055f}" \
       -p 'Kernel-A055FXXS5CXF4.tar.gz' -p 'Kernel-A055FXXS5CXF4.tar.7z' \
       -p 'kernel-a055fxxs5cxf4.tar.gz' -p 'Kernel.tar.gz' \
       -D dl/ 2>/dev/null; then
    for f in dl/*.tar.gz dl/*.tar.7z dl/*.tgz; do
      [ -f "$f" ] || continue
      VIA="GitHub Release asset $(basename "$f")"
      extract_tree "$f" && SHA=$(sha256sum "$f" | cut -d' ' -f1) || VIA=""
      rm -f "$f"
      break
    done
  else
    say "no release asset found"
  fi
fi

# ---- verdict -------------------------------------------------------------
if [ -z "$VIA" ] || [ ! -f kernel-src/tree/Makefile ]; then
  fail_instructions
fi

# sanity: vanilla + camera stack markers in source
test -d kernel-src/tree/arch/arm64
test ! -d kernel-src/tree/drivers/kernelsu
test ! -d kernel-src/tree/kernel/kernelsu
if grep -rqiE 'susfs' kernel-src/tree/kernel kernel-src/tree/fs kernel-src/tree/include 2>/dev/null | head -1 | grep -q .; then
  say "WARNING: susfs markers in source (should not happen for official OSS)"
fi

{
  echo "Source:    OFFICIAL Samsung OSS"
  echo "Package:   $PKG"
  echo "Obtained:  $VIA"
  echo "sha256:    $SHA"
  echo "Fetched:   $(date -u +%Y-%m-%dT%H:%M:%SZ) UTC"
} > kernel-src/SOURCE-INFO.txt
cat kernel-src/SOURCE-INFO.txt
echo "has_source=true" >> "$GITHUB_OUTPUT"
say "OK"

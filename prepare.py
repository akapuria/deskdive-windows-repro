"""Reconstruct the pinned public input set. No repository scripts or Cargo invocation."""
import concurrent.futures, hashlib, io, json, re, tarfile, tomllib, urllib.request
from pathlib import Path
COMMIT = "2fbecbb10422d497c9d5ae5f5815acf7d56155dc"
LOCK = "a0b55076e7fed15d24fd78c37a73b287c59f546367f944bb270a8c9cc264af6a"
ROOT = Path("C:/dd")
def digest(data):
    return hashlib.sha256(data).hexdigest()
def fetch(url):
    with urllib.request.urlopen(url,timeout=60) as response:
        if not response.url.startswith('https://'):
            raise ValueError("HTTPS required")
        data = response.read(100_000_001)
        if len(data)>100_000_000:
            raise ValueError("Input too large")
        return data
def unpack(raw, prefix, out, expected=None):
    seen, hashes, total = set(), {}, 0
    with tarfile.open(fileobj=io.BytesIO(raw),mode="r|gz") as archive:
        for item in archive:
            if item.isdir():
                continue
            if not item.isfile() or not item.name.startswith(prefix+"/"):
                raise ValueError("Unexpected archive member")
            name = item.name[len(prefix)+1:]
            total += item.size
            if (total>200_000_000 or name.casefold() in seen or re.search(r'[\\:*?"<>|\x00-\x1f]',name)
                or any(not part or part.endswith((" ",".")) or re.fullmatch(r"(?i)(nul|aux|con|prn|com[0-9]|lpt[0-9])",part.split(".")[0]) for part in name.split("/"))):
                raise ValueError("Unsafe archive path or size")
            seen.add(name.casefold())
            data = archive.extractfile(item).read()
            hashes[name] = digest(data)
            if expected is not None and expected.get(name)!=hashes[name]:
                raise ValueError("Source digest mismatch")
            target = out/name
            target.parent.mkdir(exist_ok=True,parents=True)
            with target.open("xb") as fp:
                fp.write(data)
    if expected is not None and expected!=hashes:
        raise ValueError("Incomplete source")
    return hashes
def vendor(pkg):
    name,version = pkg["name"],pkg["version"]
    key = name+"-"+version
    if pkg["source"]!="registry+https://github.com/rust-lang/crates.io-index" or not re.fullmatch(r"[A-Za-z0-9_+.\-]+",key):
        raise ValueError("Unexpected dependency source")
    data = fetch(f"https://static.crates.io/crates/{name}/{key}.crate")
    if digest(data)!=pkg["checksum"]:
        raise ValueError("Checksum mismatch for "+key)
    path = ROOT/"vendor"/key
    files = unpack(data,key,path)
    info = tomllib.loads((path/"Cargo.toml").read_text(encoding="utf8"))["package"]
    if (name,version)!=(info["name"],info["version"]):
        raise ValueError("Crate identity mismatch")
    with (path/".cargo-checksum.json").open("x",encoding="utf8") as fp:
        json.dump(dict(files=files,package=pkg["checksum"]),fp,sort_keys=True)
    return [key,pkg["checksum"]]
if __name__=="__main__":
    ROOT.mkdir()
    src = ROOT/"source"
    expected = json.loads(Path("source.json").read_bytes())
    if len(expected)!=175 or expected["Cargo.lock"]!=LOCK:
        raise ValueError("Unexpected manifest")
    unpack(fetch("https://codeload.github.com/lymvista/DeskDive/tar.gz/"+COMMIT),"DeskDive-"+COMMIT,src,expected)
    lock = (src/"Cargo.lock").read_bytes()
    packages = [p for p in tomllib.loads(lock.decode())["package"] if "source" in p]
    if len(packages)!=335:
        raise ValueError("Unexpected lock")
    with concurrent.futures.ThreadPoolExecutor(4) as pool:
        verified = list(pool.map(vendor,packages))
    (src/".cargo").mkdir(exist_ok=True)
    with (src/".cargo/config.toml").open("x") as f:
        f.write('[source.crates-io]\nreplace-with="vendored"\n[source.vendored]\ndirectory="../vendor"\n[net]\noffline=true\n')
    Path("evidence/Cargo.lock").write_bytes(lock)
    Path("evidence/inputs.json").write_text(json.dumps(dict(commit=COMMIT,files=expected,dependencies=verified),sort_keys=True))

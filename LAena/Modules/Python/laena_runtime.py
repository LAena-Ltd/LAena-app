"""LAena Python 실행기.

Swift(PythonRuntime)가 C(lapy_call)를 거쳐 부르는 함수들입니다. 모두 문자열 하나를 받아 문자열을 돌려줍니다.
iPad 안에서는 새 프로세스를 만들 수 없어서 pip도 스크립트도 같은 Python 안에서 차례로 돕니다.
"""

import glob
import importlib
import io
import json
import os
import runpy
import sys
import traceback
import zipfile

_config = {}


def _stream(fd):
    return io.TextIOWrapper(io.FileIO(fd, "w", closefd=False), encoding="utf-8", errors="replace",
                            line_buffering=True, write_through=True)


def _flush():
    for stream in (sys.stdout, sys.stderr):
        try:
            stream.flush()
        except Exception:
            pass


def setup(argument):
    """처음 한 번: 출력을 앱 콘솔로 돌리고, pip를 꺼내 두고, HTTPS 인증서를 정함"""
    config = json.loads(argument)
    _config.update(config)
    sys.stdout = sys.__stdout__ = _stream(config["stdout"])
    sys.stderr = sys.__stderr__ = _stream(config["stderr"])
    sys.stdin = sys.__stdin__ = io.StringIO("")
    for key in ("sitePackages", "runtime", "scripts"):
        os.makedirs(config[key], exist_ok=True)

    # pip: 표준 라이브러리에 들어 있는 wheel(zip)을 앱 데이터 폴더에 한 번 풀어 둠
    runtime = config["runtime"]
    if not os.path.isdir(os.path.join(runtime, "pip")):
        import ensurepip
        bundled = os.path.join(os.path.dirname(ensurepip.__file__), "_bundled")
        wheels = sorted(glob.glob(os.path.join(bundled, "pip-*.whl")))
        if wheels:
            with zipfile.ZipFile(wheels[-1]) as wheel:
                wheel.extractall(runtime)
            importlib.invalidate_caches()

    # iOS의 OpenSSL은 기기 인증서 저장소를 모름 → pip에 들어 있는 certifi 인증서 묶음을 씀
    cert = os.path.join(runtime, "pip", "_vendor", "certifi", "cacert.pem")
    if os.path.exists(cert):
        os.environ["SSL_CERT_FILE"] = cert
    os.environ["PYTHONUNBUFFERED"] = "1"
    os.environ["NO_COLOR"] = "1"
    os.environ["PIP_DISABLE_PIP_VERSION_CHECK"] = "1"
    os.environ["PIP_NO_INPUT"] = "1"

    import ssl
    try:
        import pip
        pip_version = pip.__version__
    except Exception:
        pip_version = None
    return json.dumps({
        "python": sys.version.split()[0],
        "platform": sys.platform,
        "pip": pip_version,
        "ssl": ssl.OPENSSL_VERSION,
    })


def run(argument):
    """프로젝트의 파일 하나를 __main__으로 실행하고 종료 코드를 돌려줌.

    작업 폴더와 import 위치는 프로젝트 폴더(root)라서, 하위 폴더의 파일을 실행해도
    프로젝트 맨 위의 모듈을 import할 수 있습니다.
    """
    job = json.loads(argument)
    path = job["path"]
    folder = os.path.dirname(path)
    root = job.get("root") or folder
    env = job.get("env", {})

    saved_env = {key: os.environ.get(key) for key in env}
    saved_argv, saved_path = sys.argv, list(sys.path)
    before = set(sys.modules)
    os.environ.update(env)
    sys.argv = [path] + job.get("args", [])
    for entry in reversed(list(dict.fromkeys([folder, root]))):
        sys.path.insert(0, entry)
    os.chdir(root)

    code = 0
    try:
        runpy.run_path(path, run_name="__main__")
    except SystemExit as exit:
        if exit.code is None:
            code = 0
        elif isinstance(exit.code, int):
            code = exit.code
        else:
            print(exit.code, file=sys.stderr)
            code = 1
    except KeyboardInterrupt:
        code = 130
    except BaseException:
        code = 1
        traceback.print_exc()
    finally:
        # 비밀 값은 실행이 끝나면 환경에서 지움
        for key, value in saved_env.items():
            if value is None:
                os.environ.pop(key, None)
            else:
                os.environ[key] = value
        sys.argv = saved_argv
        sys.path[:] = saved_path
        # 프로젝트의 모듈은 다음 실행 때 새로 읽게 (고친 내용이 반영되고, 다른 프로젝트의 같은 이름 모듈과 섞이지 않도록)
        prefixes = tuple(os.path.join(entry, "") for entry in (root, folder))
        for name in set(sys.modules) - before:
            module = sys.modules.get(name)
            if (getattr(module, "__file__", None) or "").startswith(prefixes):
                sys.modules.pop(name, None)
        _flush()
    return str(code)


_SKIPPED = {"__MACOSX", ".git", ".venv", "venv", "__pycache__", "node_modules", ".DS_Store"}


def unzip(argument):
    """zip을 폴더에 풀고 푼 파일 수를 돌려줌 (폴더 밖으로 나가는 경로, 맥 찌꺼기, 가상환경·.git은 건너뜀)"""
    job = json.loads(argument)
    dest = os.path.realpath(job["dest"])
    os.makedirs(dest, exist_ok=True)
    count = 0
    with zipfile.ZipFile(job["zip"]) as archive:
        for info in archive.infolist():
            parts = [part for part in info.filename.replace("\\", "/").split("/") if part]
            if not parts or any(part in _SKIPPED or part.startswith("._") for part in parts):
                continue
            target = os.path.realpath(os.path.join(dest, *parts))
            if not target.startswith(os.path.join(dest, "")):
                continue
            archive.extract(info, dest)
            if not info.is_dir():
                count += 1
    return str(count)


def pip(argument):
    """pip를 이 Python 안에서 실행 (인자 목록은 JSON)"""
    args = json.loads(argument)
    code = 1
    try:
        from pip._internal.cli.main import main
        code = main(args)
    except SystemExit as exit:
        code = exit.code if isinstance(exit.code, int) else 1
    except KeyboardInterrupt:
        code = 130
    except BaseException:
        traceback.print_exc()
    finally:
        importlib.invalidate_caches()
        _flush()
    return str(code or 0)


def packages(argument):
    """내가 설치한 패키지 목록 (JSON)"""
    import importlib.metadata as metadata
    found = {}
    for dist in metadata.distributions(path=[_config["sitePackages"]]):
        name = dist.metadata["Name"]
        if name:
            found[name.lower()] = {"name": name, "version": dist.version,
                                   "summary": dist.metadata.get("Summary") or ""}
    return json.dumps(sorted(found.values(), key=lambda item: item["name"].lower()))

#include "LAPython.h"
#include <Python/Python.h>
#include <stdlib.h>
#include <string.h>

/// 쉬는 동안에는 GIL을 놓아 둠 (스크립트가 만든 스레드가 계속 돌 수 있게)
static PyThreadState *saved_state = NULL;
static int initialized = 0;

static int fail(PyStatus status, PyConfig *config, char *error, int errorSize) {
    snprintf(error, errorSize, "%s", status.err_msg ? status.err_msg : "알 수 없는 오류");
    if (config) PyConfig_Clear(config);
    return 1;
}

int lapy_initialize(const char *home, const char *const *paths, int pathCount,
                    const char *pycache, char *error, int errorSize) {
    if (initialized) return 0;
    PyStatus status;

    PyPreConfig preconfig;
    PyPreConfig_InitIsolatedConfig(&preconfig);
    preconfig.utf8_mode = 1;
    status = Py_PreInitialize(&preconfig);
    if (PyStatus_Exception(status)) return fail(status, NULL, error, errorSize);

    PyConfig config;
    PyConfig_InitIsolatedConfig(&config);
    config.buffered_stdio = 0;
    // 앱 안 표준 라이브러리는 읽기 전용이라 .pyc는 캐시 폴더에 모아 씀 (두 번째부터 import가 빨라짐)
    config.write_bytecode = 1;
    // SIGINT 처리기가 있어야 lapy_interrupt가 KeyboardInterrupt로 바뀜
    config.install_signal_handlers = 1;

    status = PyConfig_SetBytesString(&config, &config.home, home);
    if (PyStatus_Exception(status)) return fail(status, &config, error, errorSize);
    status = PyConfig_SetBytesString(&config, &config.pycache_prefix, pycache);
    if (PyStatus_Exception(status)) return fail(status, &config, error, errorSize);
    status = PyConfig_Read(&config);
    if (PyStatus_Exception(status)) return fail(status, &config, error, errorSize);

    status = Py_InitializeFromConfig(&config);
    PyConfig_Clear(&config);
    if (PyStatus_Exception(status)) return fail(status, NULL, error, errorSize);

    // 3.11부터 sys.path는 시작할 때 계산되므로, 시작한 뒤 맨 앞에 넣음
    PyObject *sysPath = PySys_GetObject("path");
    for (int i = pathCount - 1; sysPath && i >= 0; i--) {
        PyObject *item = PyUnicode_DecodeFSDefault(paths[i]);
        if (item) {
            PyList_Insert(sysPath, 0, item);
            Py_DECREF(item);
        }
    }
    if (PyErr_Occurred()) PyErr_Clear();

    initialized = 1;
    saved_state = PyEval_SaveThread();
    return 0;
}

/// GIL을 쥔 상태에서 module.function(argument)를 부름
static char *call_locked(const char *module, const char *function, const char *argument) {
    char *result = NULL;
    PyObject *mod = PyImport_ImportModule(module);
    PyObject *value = NULL;
    if (mod) {
        value = PyObject_CallMethod(mod, function, "s", argument ? argument : "");
        Py_DECREF(mod);
    }
    if (value) {
        PyObject *text = PyObject_Str(value);
        if (text) {
            const char *utf8 = PyUnicode_AsUTF8(text);
            if (utf8) result = strdup(utf8);
            Py_DECREF(text);
        }
        Py_DECREF(value);
    }
    if (PyErr_Occurred()) {
        // PyErr_Print는 SystemExit을 만나면 앱을 끝내 버리므로 그 경우는 그냥 지움
        if (PyErr_ExceptionMatches(PyExc_SystemExit)) {
            PyErr_Clear();
        } else {
            PyErr_Print();
        }
    }
    return result;
}

char *lapy_call(const char *module, const char *function, const char *argument) {
    if (!initialized) return NULL;
    PyEval_RestoreThread(saved_state);
    char *result = call_locked(module, function, argument);
    saved_state = PyEval_SaveThread();
    return result;
}

char *lapy_call_side(const char *module, const char *function, const char *argument) {
    if (!initialized) return NULL;
    PyGILState_STATE gil = PyGILState_Ensure();
    char *result = call_locked(module, function, argument);
    PyGILState_Release(gil);
    return result;
}

void lapy_interrupt(void) {
    if (initialized) PyErr_SetInterrupt();
}

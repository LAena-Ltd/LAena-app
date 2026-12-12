// iPad에 넣은 CPython(3.12)을 Swift에서 쓰기 위한 작은 C 함수들.
// lapy_initialize와 lapy_call은 같은 스레드(PythonRuntime의 전용 스레드)에서 불러야 합니다.
#ifndef LAPython_h
#define LAPython_h

/// Python을 시작. 이 함수를 부른 스레드가 Python의 주 스레드가 됩니다.
/// home: 앱 안 python 폴더, paths: sys.path 맨 앞에 넣을 폴더들, pycache: .pyc를 쓸 폴더
/// 성공하면 0, 실패하면 error에 이유를 쓰고 0이 아닌 값
int lapy_initialize(const char *home, const char *const *paths, int pathCount,
                    const char *pycache, char *error, int errorSize);

/// `module.function(argument)`를 부르고 결과(문자열)를 돌려줌. 결과는 free()로 풀어야 함.
/// 예외가 나면 sys.stderr에 출력하고 NULL. SystemExit도 여기서 막아 앱이 꺼지지 않게 함
char *lapy_call(const char *module, const char *function, const char *argument);

/// lapy_call과 같지만 아무 스레드에서나 부를 수 있음 (스크립트가 도는 동안에도 GIL을 나눠 받아 짧은 일을 함)
char *lapy_call_side(const char *module, const char *function, const char *argument);

/// 실행 중인 Python 코드에 KeyboardInterrupt를 보냄 (아무 스레드에서나 불러도 됨)
void lapy_interrupt(void);

#endif

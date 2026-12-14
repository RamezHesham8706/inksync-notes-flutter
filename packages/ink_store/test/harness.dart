int _pass = 0, _fail = 0;
void test(String name, void Function() body) {
  try {
    body();
    _pass++;
    print('  ok   $name');
  } catch (e, st) {
    _fail++;
    print('  FAIL $name\n       $e\n${st.toString().split('\n').take(3).join('\n')}');
  }
}

void expect(bool cond, [String msg = 'expectation failed']) {
  if (!cond) throw StateError(msg);
}

void near(double a, double b, double eps, [String m = '']) =>
    expect((a - b).abs() <= eps, '$m expected $b ± $eps, got $a');

int finish() {
  print('\n$_pass passed, $_fail failed');
  return _fail == 0 ? 0 : 1;
}

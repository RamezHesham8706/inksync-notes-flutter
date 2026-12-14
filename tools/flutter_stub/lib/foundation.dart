abstract class Listenable {
  void addListener(void Function() l);
  void removeListener(void Function() l);
}
abstract class ValueListenable<T> extends Listenable {
  T get value;
}
class ChangeNotifier implements Listenable {
  final List<void Function()> _l = [];
  @override
  void addListener(void Function() l) => _l.add(l);
  @override
  void removeListener(void Function() l) => _l.remove(l);
  void notifyListeners() {
    for (final l in List.of(_l)) {
      l();
    }
  }
  void dispose() {}
}
class ValueNotifier<T> extends ChangeNotifier implements ValueListenable<T> {
  ValueNotifier(this._v);
  T _v;
  @override
  T get value => _v;
  set value(T v) {
    _v = v;
    notifyListeners();
  }
}

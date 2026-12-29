import 'dart:async';

/// Named remote-control action for desktop UI automation (release build, no Debug/CDP).
class UiRemoteAction {
  const UiRemoteAction({
    required this.name,
    required this.description,
    required this.params,
    required this.httpMethod,
    required this.httpPath,
    this.httpAliases = const <String>[],
    required this.run,
  });

  final String name;
  final String description;

  /// param name -> short description
  final Map<String, String> params;
  final String httpMethod;
  final String httpPath;
  final List<String> httpAliases;
  final Future<UiRemoteReply> Function(Map<String, dynamic> args) run;

  Map<String, dynamic> toJson() => {
        'name': name,
        'description': description,
        'params': params,
        'httpMethod': httpMethod,
        'httpPath': httpPath,
        if (httpAliases.isNotEmpty) 'httpAliases': httpAliases,
      };
}

class UiRemoteReply {
  const UiRemoteReply(this.body, {this.status = 200});

  final int status;
  final Map<String, dynamic> body;
}

class UiRemoteActionRegistry {
  final Map<String, UiRemoteAction> _byName = <String, UiRemoteAction>{};
  final Map<String, String> _pathToName = <String, String>{};

  void clear() {
    _byName.clear();
    _pathToName.clear();
  }

  void register(UiRemoteAction action) {
    _byName[action.name] = action;
    _pathToName[_key(action.httpMethod, action.httpPath)] = action.name;
    for (final String alias in action.httpAliases) {
      _pathToName[_key(action.httpMethod, alias)] = action.name;
    }
  }

  int get count => _byName.length;

  List<Map<String, dynamic>> list() {
    final names = _byName.keys.toList()..sort();
    return names.map((n) => _byName[n]!.toJson()).toList();
  }

  UiRemoteAction? byName(String name) => _byName[name];

  UiRemoteAction? byHttp(String method, String path) {
    final name = _pathToName[_key(method, path)];
    if (name == null) {
      return null;
    }
    return _byName[name];
  }

  Future<UiRemoteReply> invoke(String name, Map<String, dynamic> args) async {
    final action = _byName[name];
    if (action == null) {
      return UiRemoteReply({'ok': false, 'error': 'unknown_action', 'name': name}, status: 404);
    }
    return action.run(args);
  }

  static String _key(String method, String path) => '${method.toUpperCase()} $path';
}

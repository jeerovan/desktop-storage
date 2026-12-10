import 'dart:convert';
import 'dart:io';

import 'filesystem.dart';

const modelStoreByteLimit = 65536;

bool validModelBase(String value) {
  final uri = Uri.tryParse(value);
  return uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty &&
      uri.userInfo.isEmpty &&
      !uri.hasQuery &&
      !uri.hasFragment;
}

class ProviderSettings {
  const ProviderSettings(this.base, this.model, this.key, {String? name})
    : name = name ?? model;
  final String base, model, key, name;
  Uri get endpoint =>
      Uri.parse('${base.replaceFirst(RegExp(r'/+$'), '')}/chat/completions');
  Map<String, String> asJson() => {
    'name': name,
    'base': base,
    'model': model,
    'key': key,
  };
  factory ProviderSettings.fromJson(Map data) => ProviderSettings(
    data['base'],
    data['model'],
    data['key'],
    name: data['name'],
  );
}

class ModelProfiles {
  ModelProfiles(List<ProviderSettings> profiles, this.selected)
    : profiles = List.unmodifiable(profiles) {
    if (profiles.map((p) => p.name.toLowerCase()).toSet().length !=
            profiles.length ||
        (profiles.isEmpty
            ? selected != null
            : !profiles.any((p) => p.name == selected))) {
      throw const FormatException('Invalid saved model selection.');
    }
  }
  final List<ProviderSettings> profiles;
  final String? selected;
  ProviderSettings? get active =>
      profiles.where((p) => p.name == selected).firstOrNull;

  factory ModelProfiles.decode(String raw) {
    if (raw.isEmpty) return ModelProfiles([], null);
    final data = jsonDecode(raw) as Map;
    if (!data.containsKey('version')) {
      final old = ProviderSettings.fromJson(data);
      return ModelProfiles([old], old.name);
    }
    if (data['version'] != 2) {
      throw const FormatException('Unrecognized model settings.');
    }
    return ModelProfiles(
      (data['profiles'] as List)
          .cast<Map>()
          .map(ProviderSettings.fromJson)
          .toList(),
      data['selected'],
    );
  }

  String encode() => jsonEncode({
    'version': 2,
    'selected': selected,
    'profiles': profiles.map((p) => p.asJson()).toList(),
  });

  ModelProfiles put(ProviderSettings profile, {ProviderSettings? previous}) {
    if (profiles.any(
      (p) =>
          p.name != previous?.name &&
          p.name.toLowerCase() == profile.name.toLowerCase(),
    )) {
      throw const FormatException('Choose a different profile name.');
    }
    final updated = [
      for (final p in profiles) p.name == previous?.name ? profile : p,
      if (previous == null) profile,
    ];
    return ModelProfiles(
      updated,
      selected == previous?.name ? profile.name : selected,
    );
  }

  ModelProfiles remove(ProviderSettings profile) {
    final rest = profiles.where((p) => p.name != profile.name).toList();
    return ModelProfiles(
      rest,
      selected == profile.name ? rest.firstOrNull?.name : selected,
    );
  }
}

class ProfileStore {
  Future<ModelProfiles> load() async {
    final res = await Process.run(StorageFs().executable, [
      'provider-read',
    ], stdoutEncoding: utf8);
    if (res.exitCode != 0) {
      throw const FileSystemException(
        'Could not read model profiles. Unlock your desktop keyring and retry.',
      );
    }
    try {
      return ModelProfiles.decode(res.stdout as String);
    } on FormatException {
      throw const FormatException(
        'The saved model profiles could not be read.',
      );
    } on TypeError {
      throw const FormatException(
        'The saved model profiles have an unrecognized format.',
      );
    }
  }

  Future<void> save(ModelProfiles profiles) async {
    final value = profiles.encode();
    if (utf8.encode(value).length > modelStoreByteLimit) {
      throw const FormatException(
        'These model profiles exceed the keyring record size limit.',
      );
    }
    final process = await Process.start(StorageFs().executable, [
      'provider-save',
    ]);
    process.stdin.write(value);
    await process.stdin.close();
    if (await process.exitCode != 0) {
      throw const FileSystemException(
        'Could not save model profiles. Unlock your desktop keyring and retry.',
      );
    }
  }
}

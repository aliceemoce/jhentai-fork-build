import 'dart:convert';

import 'package:get/get.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:uuid/uuid.dart';

import '../service/jh_service.dart';

DownloadQueueSetting downloadQueueSetting = DownloadQueueSetting();

class DownloadQueueSetting with JHLifeCircleBeanWithConfigStorage implements JHLifeCircleBean {
  RxBool enableQueueServer = true.obs;
  RxInt queuePort = 27182.obs;
  late String queueToken;
  RxInt pollIntervalSeconds = 2.obs;

  @override
  ConfigEnum get configEnum => ConfigEnum.downloadQueueSetting;

  @override
  Future<void> doInitBean() async {
    queueToken = const Uuid().v4();
  }

  @override
  void applyBeanConfig(String configString) {
    Map map = jsonDecode(configString);

    enableQueueServer.value = map['enableQueueServer'] ?? enableQueueServer.value;
    queuePort.value = map['queuePort'] ?? queuePort.value;
    queueToken = map['queueToken'] ?? queueToken;
    pollIntervalSeconds.value = map['pollIntervalSeconds'] ?? pollIntervalSeconds.value;
  }

  @override
  String toConfigString() {
    return jsonEncode({
      'enableQueueServer': enableQueueServer.value,
      'queuePort': queuePort.value,
      'queueToken': queueToken,
      'pollIntervalSeconds': pollIntervalSeconds.value,
    });
  }

  @override
  void doAfterBeanReady() {
    saveBeanConfig();
  }

  Future<void> saveEnableQueueServer(bool value) async {
    enableQueueServer.value = value;
    await saveBeanConfig();
  }

  Future<void> saveQueuePort(int port) async {
    queuePort.value = port;
    await saveBeanConfig();
  }

  Future<void> regenerateToken() async {
    queueToken = const Uuid().v4();
    await saveBeanConfig();
  }

  Future<void> savePollIntervalSeconds(int seconds) async {
    pollIntervalSeconds.value = seconds;
    await saveBeanConfig();
  }
}

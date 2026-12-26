import 'dart:math';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/utils/screen_size_util.dart';

import '../config/runtime_flags.dart';
import '../config/ui_config.dart';
import '../service/log.dart';

void snack(
  String title,
  String message, {
  bool isShort = true,
  VoidCallback? onPressed,
}) async {
  final context = Get.context;
  if (context == null || jhHeadlessCliMode) {
    log.warning('snack(headless): $title — $message');
    return;
  }

  ScaffoldMessenger.of(context).hideCurrentSnackBar();
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          if (onPressed != null) {
            onPressed();
            ScaffoldMessenger.of(context).hideCurrentSnackBar();
          }
        },
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: const TextStyle(fontSize: 18)),
            Text(message, style: const TextStyle(fontSize: 12)).marginOnly(top: 6),
          ],
        ),
      ),
      showCloseIcon: onPressed == null,
      action: onPressed == null ? null : SnackBarAction(label: '->', onPressed: onPressed),
      duration: Duration(milliseconds: isShort ? 3000 : 5000),

      /// Flutter 3.38 起带 action 的 SnackBar 默认不再自动消失，用 persist 恢复按 duration 自动消失
      persist: false,
      behavior: styleSetting.isInMobileLayout ? null : SnackBarBehavior.floating,
      width: styleSetting.isInMobileLayout ? null : max(fullScreenWidth / 2, UIConfig.snackWidth),
    ),
  );
}

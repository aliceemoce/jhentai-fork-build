import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/database/dao/gallery_history_dao.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/extension/get_logic_extension.dart';
import 'package:jhentai/src/widget/eh_alert_dialog.dart';
import 'package:jhentai/src/widget/eh_context_menu.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';

import '../../model/gallery.dart';
import '../../model/gallery_history_model.dart';
import '../../service/history_service.dart';
import '../../utils/convert_util.dart';
import '../../utils/reading_history_util.dart';
import '../../service/log.dart';
import '../base/old_base_page_logic.dart';
import 'history_page_state.dart';

class HistoryPageLogic extends OldBasePageLogic {
  @override
  final HistoryPageState state = HistoryPageState();

  bool _historyListenerAttached = false;

  /// Serializes listener callbacks so quick successive changes are applied in order.
  Future<void> _pendingHistoryChange = Future<void>.value();

  @override
  bool get useSearchConfig => false;

  @override
  Future<void> onInit() async {
    await super.onInit();
    if (!_historyListenerAttached) {
      historyService.revision.addListener(_onHistoryChanged);
      _historyListenerAttached = true;
    }
  }

  @override
  void onClose() {
    if (_historyListenerAttached) {
      historyService.revision.removeListener(_onHistoryChanged);
      _historyListenerAttached = false;
    }
    super.onClose();
  }

  void _onHistoryChanged() {
    final int gid = historyService.lastChangedGid;
    _pendingHistoryChange = _pendingHistoryChange.then((_) => _applyHistoryChange(gid));
  }

  /// [HistoryPageLogic] is a permanent logic, so its list is loaded once and
  /// kept alive offstage. Apply persisted history changes in place so newly read
  /// galleries show up and the newest-read gallery stays on top without a restart.
  Future<void> _applyHistoryChange(int gid) async {
    if (isClosed) {
      return;
    }

    if (gid <= 0) {
      await _reloadFirstPage();
      return;
    }

    GalleryHistoryV2Data? row;
    try {
      row = await GalleryHistoryDao.selectByGid(gid);
    } catch (e, s) {
      log.error('Reload history row failed! gid=$gid', e, s);
      return;
    }
    if (isClosed) {
      return;
    }

    if (row == null) {
      final int before = state.galleries.length;
      state.galleries.removeWhere((Gallery g) => g.gid == gid);
      if (state.galleries.length != before) {
        updateSafely([bodyId]);
      }
      return;
    }

    Gallery gallery;
    try {
      gallery = galleryHistoryModel2Gallery(GalleryHistoryModel.fromJson(jsonDecode(row.jsonBody)));
    } catch (e, s) {
      log.error('Parse history row failed! gid=$gid', e, s);
      return;
    }

    if (moveGalleryToFront(state.galleries, gallery)) {
      if (state.loadingState == LoadingState.noData) {
        state.loadingState = LoadingState.idle;
      }
      updateSafely([bodyId, loadingStateId]);
    }
  }

  Future<void> _reloadFirstPage() async {
    if (isClosed) {
      return;
    }
    if (state.loadingState == LoadingState.loading || state.refreshState == LoadingState.loading) {
      /// Wait for the in-flight load to finish, then re-read page 0.
      Future<void>.delayed(const Duration(milliseconds: 400), () {
        if (!isClosed) {
          _onHistoryChanged();
        }
      });
      return;
    }
    await handleRefresh();
  }

  @override
  Future<List<dynamic>> getGalleriesAndPageInfoByPage(int pageIndex) async {
    log.info('Get history by page index $pageIndex');

    int pageCount = await historyService.getPageCount();
    List<GalleryHistoryModel> galleryModels = await historyService.getByPageIndex(pageIndex);
    List<Gallery> galleries = galleryModels.map(galleryHistoryModel2Gallery).toList();

    return [
      galleries,
      pageCount,
      pageIndex >= 1 ? pageIndex - 1 : null,
      pageIndex < pageCount - 1 ? pageIndex + 1 : null,
    ];
  }

  Future<void> handleTapDeleteButton() async {
    bool? result = await Get.dialog(EHDialog(title: 'delete'.tr + '?'));

    if (result == true) {
      await historyService.deleteAll();
      handleClearAndRefresh();
    }
  }

  @override
  void handleLongPressCard(BuildContext context, Gallery gallery, {Offset? position}) {
    showEHContextMenu(
      context,
      position: position,
      actions: [
        EHContextMenuAction(
          text: 'delete'.tr,
          color: UIConfig.alertColor(context),
          onTap: () => delete(gallery.gid),
        ),
      ],
    );
  }

  @override
  void handleSecondaryTapCard(BuildContext context, Gallery gallery, {Offset? position}) {
    handleLongPressCard(context, gallery, position: position);
  }

  Future<void> delete(int gid) async {
    await historyService.delete(gid);
    state.galleries.removeWhere((g) => g.gid == gid);
    updateSafely([bodyId]);
  }
}
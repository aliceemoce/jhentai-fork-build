import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/extension/widget_extension.dart';
import 'package:jhentai/src/model/tab_bar_icon.dart';
import 'package:jhentai/src/pages/download/download_base_page.dart';
import 'package:jhentai/src/service/tag_search_order_service.dart';
import 'package:url_launcher/url_launcher_string.dart';

import '../../../consts/locale_consts.dart';
import '../../../l18n/locale_text.dart';
import '../../../model/jh_layout.dart';
import '../../../routes/routes.dart';
import '../../../service/tag_translation_service.dart';
import '../../../service/gallery_title_service.dart';
import '../../../setting/preference_setting.dart';
import '../../../setting/style_setting.dart';
import '../../../utils/locale_util.dart';
import '../../../utils/route_util.dart';
import '../../../widget/loading_state_indicator.dart';

class SettingPreferencePage extends StatelessWidget {
  const SettingPreferencePage({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(centerTitle: true, title: Text('preferenceSetting'.tr)),
      body: Obx(
        () => SafeArea(
          child: ListView(
            padding: const EdgeInsets.only(top: 16),
            children: [
              _buildLanguage(),
              _buildTagTranslate(),
              _buildTagOrderOptimization(),
              _buildDefaultTab(),
              _buildDefaultDownloadTab(),
              if (styleSetting.isInV2Layout) _buildSimpleDashboardMode(),
              /// 首页起始天数：桌面布局也须可开关（Y-020）；原先仅 V2 布局可见导致桌面偏好页找不到该项。
              if (styleSetting.isInV2Layout || styleSetting.actualLayout == LayoutMode.desktop) _buildHomeFeedExcludeRecent(),
              if ((styleSetting.isInV2Layout || styleSetting.actualLayout == LayoutMode.desktop) &&
                  preferenceSetting.homeFeedExcludeRecent.value)
                _buildHomeFeedStartDaysAgo(context),
              if (styleSetting.isInV2Layout) _buildShowBottomNavigation(),
              if (styleSetting.isInV2Layout || styleSetting.actualLayout == LayoutMode.desktop) _buildHideScroll2TopButton(),
              _buildPreloadGalleryCover(),
              _buildEnableSwipeBackGesture(),
              if (styleSetting.isInV2Layout) _buildEnableLeftMenuDrawerGesture(),
              if (styleSetting.isInV2Layout) _buildQuickSearch(),
              if (styleSetting.isInV2Layout) _buildDrawerGestureEdgeWidth(context),
              _buildShowAllGalleryTitles(),
              _buildPreferJapaneseTitle(),
              _buildShowGalleryTagVoteStatus(),
              _buildShowComments(),
              _buildShowAllComments(),
              _buildEnableDefaultFavorite(),
              _buildEnableDefaultTagSet(),
              if (GetPlatform.isDesktop && styleSetting.isInDesktopLayout) _buildLaunchInFullScreen(),
              _buildTagSearchConfig(),
              if (preferenceSetting.enableTagZHTranslation.isTrue) _buildShowR18GImageDirectly().fadeIn(const Key('showR18GImageDirectly')),
              _buildShowUtcTime(),
              _buildShowDawnInfo(),
              _buildShowEncounterMonster(),
              _buildUseBuiltInBlockedUsers(),
              _buildConfirmDestructiveActions(),
              _buildBlockRules(),
              _buildDeletedDownloadRecords(),
            ],
          ).withListTileTheme(context),
        ),
      ),
    );
  }

  Widget _buildLanguage() {
    return ListTile(
      title: Text('language'.tr),
      trailing: DropdownButton<Locale>(
        value: preferenceSetting.locale.value,
        elevation: 4,
        alignment: AlignmentDirectional.centerEnd,
        onChanged: (Locale? newValue) => preferenceSetting.saveLanguage(newValue!),
        items: LocaleText()
            .keys
            .keys
            .map((localeCode) => DropdownMenuItem(
                  child: Text(LocaleConsts.localeCode2Description[localeCode]!),
                  value: localeCode2Locale(localeCode),
                ))
            .toList(),
      ),
    );
  }

  Widget _buildTagTranslate() {
    return ListTile(
      title: Text('enableTagZHTranslation'.tr),
      subtitle: tagTranslationService.loadingState.value == LoadingState.success
          ? Text('${'version'.tr}: ${tagTranslationService.timeStamp.value!}', style: const TextStyle(fontSize: 12))
          : tagTranslationService.loadingState.value == LoadingState.loading
              ? Text(
                  '${'downloadTagTranslationHint'.tr}${tagTranslationService.downloadProgress.value}',
                  style: const TextStyle(fontSize: 12),
                )
              : tagTranslationService.loadingState.value == LoadingState.error
                  ? Text('downloadFailed'.tr, style: const TextStyle(fontSize: 12))
                  : null,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          LoadingStateIndicator(
            useCupertinoIndicator: true,
            loadingState: tagTranslationService.loadingState.value,
            indicatorRadius: 10,
            width: 40,
            idleWidgetBuilder: () => IconButton(onPressed: tagTranslationService.fetchDataFromGithub, icon: const Icon(Icons.refresh)),
            errorWidgetSameWithIdle: true,
            successWidgetSameWithIdle: true,
          ),
          Switch(
            value: preferenceSetting.enableTagZHTranslation.value,
            onChanged: (value) {
              preferenceSetting.saveEnableTagZHTranslation(value);
              if (value == true && tagTranslationService.loadingState.value != LoadingState.success) {
                tagTranslationService.fetchDataFromGithub();
              }
            },
          )
        ],
      ),
    );
  }

  Widget _buildTagOrderOptimization() {
    return ListTile(
      title: Text('zhTagSearchOrderOptimization'.tr),
      subtitle: tagSearchOrderOptimizationService.loadingState.value == LoadingState.success
          ? Text('${'version'.tr}: ${tagSearchOrderOptimizationService.version.value!}', style: const TextStyle(fontSize: 12))
          : tagSearchOrderOptimizationService.loadingState.value == LoadingState.loading
              ? Text(
                  '${'downloadTagTranslationHint'.tr}${tagSearchOrderOptimizationService.downloadProgress.value}',
                  style: const TextStyle(fontSize: 12),
                )
              : tagSearchOrderOptimizationService.loadingState.value == LoadingState.error
                  ? Text('downloadFailed'.tr, style: const TextStyle(fontSize: 12))
                  : Text('zhTagSearchOrderOptimizationHint'.tr),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          LoadingStateIndicator(
            useCupertinoIndicator: true,
            loadingState: tagSearchOrderOptimizationService.loadingState.value,
            indicatorRadius: 10,
            width: 40,
            idleWidgetBuilder: () => IconButton(onPressed: tagSearchOrderOptimizationService.fetchDataFromGithub, icon: const Icon(Icons.refresh)),
            errorWidgetSameWithIdle: true,
            successWidgetSameWithIdle: true,
          ),
          Switch(
            value: preferenceSetting.enableTagZHSearchOrderOptimization.value,
            onChanged: (value) {
              preferenceSetting.saveEnableTagZHSearchOrderOptimization(value);
              if (value == true && tagSearchOrderOptimizationService.loadingState.value != LoadingState.success) {
                tagSearchOrderOptimizationService.fetchDataFromGithub();
              }
            },
          )
        ],
      ),
    );
  }

  Widget _buildDefaultTab() {
    return ListTile(
      title: Text('defaultTab'.tr),
      trailing: DropdownButton<TabBarIconNameEnum>(
        value: preferenceSetting.defaultTab.value,
        elevation: 4,
        alignment: AlignmentDirectional.centerEnd,
        onChanged: (TabBarIconNameEnum? newValue) => preferenceSetting.saveDefaultTab(newValue!),
        items: [
          /// 全枚举生成：fork 给 [TabBarIconNameEnum] 追加了 thumbnailSearch/autoDownload/
          /// statsSearch，并把默认值改成 thumbnailSearch。手写 5 项时 value 在 items 里
          /// 找不到匹配项，DropdownButton 直接断言红屏。
          for (final TabBarIconNameEnum value in TabBarIconNameEnum.values)
            DropdownMenuItem(
              child: Text(value.name.tr),
              value: value,
            ),
        ],
      ),
    );
  }

  Widget _buildDefaultDownloadTab() {
    return ListTile(
      title: Text('defaultDownloadTab'.tr),
      trailing: DropdownButton<DownloadPageGalleryType>(
        value: preferenceSetting.defaultDownloadTab.value,
        elevation: 4,
        alignment: AlignmentDirectional.centerEnd,
        onChanged: (DownloadPageGalleryType? newValue) => preferenceSetting.saveDefaultDownloadTab(newValue!),
        items: [
          DropdownMenuItem(
            child: Text('download'.tr),
            value: DownloadPageGalleryType.download,
          ),
          DropdownMenuItem(
            child: Text('archive'.tr),
            value: DownloadPageGalleryType.archive,
          ),
          DropdownMenuItem(
            child: Text('local'.tr),
            value: DownloadPageGalleryType.local,
          ),
        ],
      ),
    );
  }

  Widget _buildSimpleDashboardMode() {
    return SwitchListTile(
      title: Text('simpleDashboardMode'.tr),
      subtitle: Text('simpleDashboardModeHint'.tr),
      value: preferenceSetting.simpleDashboardMode.value,
      onChanged: preferenceSetting.saveSimpleDashboardMode,
    );
  }

  Widget _buildHomeFeedExcludeRecent() {
    return SwitchListTile(
      title: Text('homeFeedExcludeRecent'.tr),
      subtitle: Text('homeFeedExcludeRecentHint'.tr),
      value: preferenceSetting.homeFeedExcludeRecent.value,
      onChanged: preferenceSetting.saveHomeFeedExcludeRecent,
    );
  }

  Widget _buildHomeFeedStartDaysAgo(BuildContext context) {
    return ListTile(
      title: Text('homeFeedStartDaysAgo'.tr),
      subtitle: Text('homeFeedStartDaysAgoHint'.tr),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 180,
            child: SliderTheme(
              data: SliderTheme.of(context).copyWith(showValueIndicator: ShowValueIndicator.onlyForDiscrete),
              child: Slider(
                min: 1,
                max: 90,
                divisions: 89,
                label: preferenceSetting.homeFeedStartDaysAgo.value.toString(),
                value: preferenceSetting.homeFeedStartDaysAgo.value.toDouble(),
                onChanged: (double v) => preferenceSetting.saveHomeFeedStartDaysAgo(v.round()),
              ),
            ),
          ),
          SizedBox(
            width: 36,
            child: Text(
              '${preferenceSetting.homeFeedStartDaysAgo.value}',
              textAlign: TextAlign.end,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildShowBottomNavigation() {
    return SwitchListTile(
      title: Text('hideBottomBar'.tr),
      value: preferenceSetting.hideBottomBar.value,
      onChanged: preferenceSetting.saveHideBottomBar,
    );
  }

  Widget _buildHideScroll2TopButton() {
    return ListTile(
      title: Text('hideScroll2TopButton'.tr),
      trailing: DropdownButton<Scroll2TopButtonModeEnum>(
        value: preferenceSetting.hideScroll2TopButton.value,
        elevation: 4,
        alignment: AlignmentDirectional.centerEnd,
        onChanged: (Scroll2TopButtonModeEnum? newValue) => preferenceSetting.saveHideScroll2TopButton(newValue!),
        items: [
          DropdownMenuItem(
            child: Text('whenScrollUp'.tr),
            value: Scroll2TopButtonModeEnum.scrollUp,
          ),
          DropdownMenuItem(
            child: Text('whenScrollDown'.tr),
            value: Scroll2TopButtonModeEnum.scrollDown,
          ),
          DropdownMenuItem(
            child: Text('never'.tr),
            value: Scroll2TopButtonModeEnum.never,
          ),
          DropdownMenuItem(
            child: Text('always'.tr),
            value: Scroll2TopButtonModeEnum.always,
          ),
        ],
      ),
    );
  }

  Widget _buildPreloadGalleryCover() {
    return SwitchListTile(
      title: Text('preloadGalleryCover'.tr),
      subtitle: Text('preloadGalleryCoverHint'.tr),
      value: preferenceSetting.preloadGalleryCover.value,
      onChanged: preferenceSetting.savePreloadGalleryCover,
    );
  }

  Widget _buildEnableSwipeBackGesture() {
    return SwitchListTile(
      title: Text('enableSwipeBackGesture'.tr),
      subtitle: Text('needRestart'.tr),
      value: preferenceSetting.enableSwipeBackGesture.value,
      onChanged: preferenceSetting.saveEnableSwipeBackGesture,
    );
  }

  Widget _buildEnableLeftMenuDrawerGesture() {
    return SwitchListTile(
      title: Text('enableLeftMenuDrawerGesture'.tr),
      value: preferenceSetting.enableLeftMenuDrawerGesture.value,
      onChanged: preferenceSetting.saveEnableLeftMenuDrawerGesture,
    );
  }

  Widget _buildQuickSearch() {
    return SwitchListTile(
      title: Text('enableQuickSearchDrawerGesture'.tr),
      value: preferenceSetting.enableQuickSearchDrawerGesture.value,
      onChanged: preferenceSetting.saveEnableQuickSearchDrawerGesture,
    );
  }

  Widget _buildDrawerGestureEdgeWidth(BuildContext context) {
    return ListTile(
      title: Text('drawerGestureEdgeWidth'.tr),
      trailing: Obx(() {
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SliderTheme(
              data: SliderTheme.of(context).copyWith(showValueIndicator: ShowValueIndicator.onlyForDiscrete),
              child: Slider(
                min: 20,
                max: 300,
                label: preferenceSetting.drawerGestureEdgeWidth.value.toString(),
                value: preferenceSetting.drawerGestureEdgeWidth.value.toDouble(),
                onChanged: (value) {
                  preferenceSetting.drawerGestureEdgeWidth.value = value.toInt();
                },
                onChangeEnd: (value) {
                  preferenceSetting.saveDrawerGestureEdgeWidth(value.toInt());
                },
              ),
            ),
          ],
        );
      }),
    );
  }

  Widget _buildShowAllGalleryTitles() {
    return SwitchListTile(
      title: Text('showAllGalleryTitles'.tr),
      subtitle: Text('showAllGalleryTitlesHint'.tr),
      value: preferenceSetting.showAllGalleryTitles.value,
      onChanged: preferenceSetting.saveShowAllGalleryTitles,
    );
  }

  Widget _buildPreferJapaneseTitle() {
    return Obx(
      () => SwitchListTile(
        title: Text('preferJapaneseTitle'.tr),
        subtitle: Text('preferJapaneseTitleHint'.tr),
        value: preferenceSetting.preferJapaneseTitle.value,
        onChanged: (bool value) async {
          await preferenceSetting.savePreferJapaneseTitle(value);
          /// Bump so every mounted title leaf picks the new language at once.
          galleryTitleService.revision.value++;
        },
      ),
    );
  }

  Widget _buildShowGalleryTagVoteStatus() {
    return SwitchListTile(
      title: Text('showGalleryTagVoteStatus'.tr),
      subtitle: Text('showGalleryTagVoteStatusHint'.tr),
      value: preferenceSetting.showGalleryTagVoteStatus.value,
      onChanged: preferenceSetting.saveShowGalleryTagVoteStatus,
    );
  }

  Widget _buildShowComments() {
    return SwitchListTile(
      title: Text('showComments'.tr),
      subtitle: Text('showCommentsHint'.tr),
      value: preferenceSetting.showComments.value,
      onChanged: preferenceSetting.saveShowComments,
    );
  }

  Widget _buildShowAllComments() {
    return SwitchListTile(
      title: Text('showAllComments'.tr),
      subtitle: Text('showAllCommentsHint'.tr),
      value: preferenceSetting.showAllComments.value,
      onChanged: preferenceSetting.saveShowAllComments,
    );
  }

  Widget _buildShowR18GImageDirectly() {
    return SwitchListTile(
      title: Text('showR18GImageDirectly'.tr),
      value: preferenceSetting.showR18GImageDirectly.value,
      onChanged: preferenceSetting.saveShowR18GImageDirectly,
    );
  }

  Widget _buildEnableDefaultFavorite() {
    return SwitchListTile(
      title: Text('enableDefaultFavorite'.tr),
      subtitle: Text(preferenceSetting.enableDefaultFavorite.isTrue ? 'enableDefaultFavoriteHint'.tr : 'disableDefaultFavoriteHint'.tr),
      value: preferenceSetting.enableDefaultFavorite.value,
      onChanged: preferenceSetting.saveEnableDefaultFavorite,
    );
  }

  Widget _buildEnableDefaultTagSet() {
    return SwitchListTile(
      title: Text('enableDefaultTagSet'.tr),
      subtitle: Text(preferenceSetting.enableDefaultTagSet.isTrue ? 'enableDefaultTagSetHint'.tr : 'disableDefaultTagSetHint'.tr),
      value: preferenceSetting.enableDefaultTagSet.value,
      onChanged: preferenceSetting.saveEnableDefaultTagSet,
    );
  }

  Widget _buildLaunchInFullScreen() {
    return SwitchListTile(
      title: Text('launchInFullScreen'.tr),
      subtitle: Text('launchInFullScreenHint'.tr),
      value: preferenceSetting.launchInFullScreen.value,
      onChanged: preferenceSetting.saveLaunchInFullScreen,
    );
  }

  Widget _buildTagSearchConfig() {
    return ListTile(
      title: Text('searchBehaviour'.tr),
      subtitle: Text(
        preferenceSetting.searchBehaviour.value == SearchBehaviour.inheritAll
            ? 'inheritAllHint'.tr
            : preferenceSetting.searchBehaviour.value == SearchBehaviour.inheritPartially
                ? 'inheritPartiallyHint'.tr
                : 'noneHint'.tr,
      ),
      trailing: DropdownButton<SearchBehaviour>(
        value: preferenceSetting.searchBehaviour.value,
        elevation: 4,
        alignment: AlignmentDirectional.centerEnd,
        onChanged: (SearchBehaviour? newValue) => preferenceSetting.saveTagSearchConfig(newValue!),
        items: [
          DropdownMenuItem(
            child: Text('inheritAll'.tr),
            value: SearchBehaviour.inheritAll,
          ),
          DropdownMenuItem(
            child: Text('inheritPartially'.tr),
            value: SearchBehaviour.inheritPartially,
          ),
          DropdownMenuItem(
            child: Text('none'.tr),
            value: SearchBehaviour.none,
          ),
        ],
      ),
    );
  }

  Widget _buildShowUtcTime() {
    return SwitchListTile(
      title: Text('showUtcTime'.tr),
      value: preferenceSetting.showUtcTime.value,
      onChanged: preferenceSetting.saveShowUtcTime,
    );
  }

  Widget _buildBlockRules() {
    return ListTile(
      title: Text('blockingRules'.tr),
      subtitle: Text('blockingRulesHint'.tr),
      trailing: const Icon(Icons.keyboard_arrow_right),
      onTap: () => toRoute(Routes.blockingRules),
    );
  }

  Widget _buildDeletedDownloadRecords() {
    return ListTile(
      dense: true,
      title: Text('deletedDownloadRecords'.tr, style: TextStyle(fontSize: 13, color: Colors.grey.shade600)),
      subtitle: Text('deletedDownloadRecordsHint'.tr, style: TextStyle(fontSize: 11, color: Colors.grey.shade500)),
      trailing: Icon(Icons.keyboard_arrow_right, size: 18, color: Colors.grey.shade500),
      onTap: () => toRoute(Routes.deletedDownloadRecords),
    );
  }

  Widget _buildShowDawnInfo() {
    return SwitchListTile(
      title: Text('showDawnInfo'.tr),
      value: preferenceSetting.showDawnInfo.value,
      onChanged: preferenceSetting.saveShowDawnInfo,
    );
  }

  Widget _buildShowEncounterMonster() {
    return SwitchListTile(
      title: Text('showEncounterMonster'.tr),
      value: preferenceSetting.showHVInfo.value,
      onChanged: preferenceSetting.saveShowHVInfo,
    );
  }

  Widget _buildUseBuiltInBlockedUsers() {
    return ListTile(
      title: Text('useBuiltInBlockedUsers'.tr),
      subtitle: Text('useBuiltInBlockedUsersHint'.tr),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            icon: const Icon(Icons.help),
            onPressed: () => launchUrlString(
              'https://raw.githubusercontent.com/jiangtian616/JHenTai/refs/heads/master/built_in_blocked_user.json',
              mode: LaunchMode.externalApplication,
            ),
          ),
          Switch(
            value: preferenceSetting.useBuiltInBlockedUsers.value,
            onChanged: preferenceSetting.saveUseBuiltInBlockedUsers,
          )
        ],
      ),
    );
  }

  Widget _buildConfirmDestructiveActions() {
    return SwitchListTile(
      title: Text('confirmDestructiveActions'.tr),
      subtitle: Text('confirmDestructiveActionsHint'.tr),
      value: preferenceSetting.confirmDestructiveActions.value,
      onChanged: preferenceSetting.saveConfirmDestructiveActions,
    );
  }
}

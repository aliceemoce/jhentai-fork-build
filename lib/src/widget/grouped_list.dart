import 'package:flutter/rendering.dart';
import 'dart:async';

import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/extension/get_logic_extension.dart';
import 'package:jhentai/src/widget/fade_slide_widget.dart';

import 'eh_wheel_speed_controller.dart';

class GroupedListLogic extends GetxController {}

class GroupedList<G, E> extends StatefulWidget {
  final Map<G, bool> groups;
  final List<E> elements;

  final G Function(E element) elementGroup;
  final String Function(G group) groupUniqueKey;
  final String Function(E element) elementUniqueKey;
  final Widget Function(BuildContext context, G group, bool isOpen) groupBuilder;
  final Widget Function(BuildContext context, G group, E element, bool isOpen) elementBuilder;

  final int maxGalleryNum4Animation;

  final ScrollController? scrollController;

  final GroupedListController? controller;

  /// Used by [GroupedListController.ensureVisible] fallback when GlobalKey layout is not ready.
  final double scrollGroupHeaderExtent;

  final double scrollElementExtent;

  const GroupedList({
    Key? key,
    required this.groups,
    required this.elements,
    required this.elementGroup,
    required this.elementUniqueKey,
    required this.groupUniqueKey,
    required this.groupBuilder,
    required this.elementBuilder,
    required this.maxGalleryNum4Animation,
    this.scrollController,
    this.controller,
    this.scrollGroupHeaderExtent = 0,
    this.scrollElementExtent = 0,
  }) : super(key: key);

  @override
  State<GroupedList<G, E>> createState() => _GroupedListState<G, E>();
}

class _GroupedListState<G, E> extends State<GroupedList<G, E>> {
  late GroupedListLogic logic;

  late int maxGalleryNum4Animation;

  late ScrollController scrollController;

  late GroupedListController controller;

  final Map<G, bool> _groups = {};
  Map<G, List<E>> _group2Elements = {};

  final Map<Object, Completer<void>> _deletingElements = {};
  final Map<String, GlobalKey> _elementKeys = {};

  @override
  void initState() {
    super.initState();

    logic = GroupedListLogic();

    maxGalleryNum4Animation = widget.maxGalleryNum4Animation;

    _initGroupsAndElements(widget);

    if (widget.scrollController == null) {
      scrollController = ScrollController();
    } else {
      scrollController = widget.scrollController!;
    }

    if (widget.controller == null) {
      controller = GroupedListController();
    } else {
      controller = widget.controller!;
    }
    controller.attach(this);
  }

  @override
  void dispose() {
    super.dispose();

    logic.dispose();
    controller.detach();
  }

  @override
  void didUpdateWidget(covariant GroupedList<G, E> oldWidget) {
    super.didUpdateWidget(oldWidget);

    maxGalleryNum4Animation = widget.maxGalleryNum4Animation;

    _initGroupsAndElements(widget);
  }

  @override
  Widget build(BuildContext context) {
    // return _buildInListView();

    return _buildInCustomScrollView(context);
  }

  EHWheelSpeedController _buildInListView() {
    return EHWheelSpeedController(
      controller: scrollController,
      child: ListView.builder(
        controller: scrollController,
        scrollCacheExtent: ScrollCacheExtent.pixels(200),
        itemCount: _groups.length + widget.elements.length,
        itemBuilder: (context, index) {
          int i = 0;
          int groupIndex = 0;
          while (true) {
            G group = _groups.keys.elementAt(groupIndex);

            if (i == index) {
              return _buildGroup(group, context);
            }

            List<E> elements = _group2Elements[group] ?? [];

            if (i + 1 + elements.length > index) {
              return _buildElement(
                context,
                elements[index - i - 1],
                group,
                elements.length <= maxGalleryNum4Animation,
              );
            }

            i += 1 + elements.length;
            groupIndex++;
          }
        },
      ),
    );
  }

  EHWheelSpeedController _buildInCustomScrollView(BuildContext context) {
    return EHWheelSpeedController(
      controller: scrollController,
      child: CustomScrollView(
        controller: scrollController,
        scrollCacheExtent: ScrollCacheExtent.pixels(200),
        slivers: _buildSlivers(context),
      ),
    );
  }

  List<Widget> _buildSlivers(BuildContext context) {
    List<Widget> slivers = [];

    for (G group in _groups.keys) {
      slivers.add(_buildGroupSliver(context, group));

      final bool isOpen = _groups[group] == true;
      if ((isOpen || _deletingElements.isNotEmpty) && _group2Elements.containsKey(group)) {
        slivers.add(_buildElementsSliver(context, _group2Elements[group]!, group));
      }
    }

    return slivers;
  }

  Widget _buildGroupSliver(BuildContext context, G group) {
    return SliverToBoxAdapter(
      child: _buildGroup(group, context),
    );
  }

  Widget _buildElementsSliver(BuildContext context, List<E> elements, G group) {
    final bool enableAnimation = elements.length <= maxGalleryNum4Animation;
    if (!enableAnimation && widget.scrollElementExtent > 0) {
      return SliverFixedExtentList(
        itemExtent: widget.scrollElementExtent,
        delegate: SliverChildBuilderDelegate(
          (BuildContext context, int index) {
            final E element = elements[index];
            final String elementKey = widget.elementUniqueKey(element);
            return GetBuilder<GroupedListLogic>(
              id: 'element::$elementKey',
              global: false,
              init: logic,
              builder: (_) => widget.elementBuilder(context, group, element, _groups[group] ?? false),
            );
          },
          childCount: elements.length,
        ),
      );
    }

    return SliverList(
      delegate: SliverChildBuilderDelegate(
        (context, index) {
          return GetBuilder<GroupedListLogic>(
            id: 'group::${widget.groupUniqueKey(group)}',
            global: false,
            init: logic,
            builder: (_) {
              return _buildElement(context, elements[index], group, enableAnimation);
            },
          );
        },
        childCount: elements.length,
      ),
    );
  }

  GetBuilder<GroupedListLogic> _buildGroup(group, BuildContext context) {
    return GetBuilder<GroupedListLogic>(
      id: 'group::${widget.groupUniqueKey(group)}',
      global: false,
      init: logic,
      builder: (_) {
        bool isOpen = _groups[group] ?? false;
        return widget.groupBuilder(context, group, isOpen);
      },
    );
  }

  Widget _buildElement(BuildContext context, E element, G group, bool enableAnimation) {
    final String elementKey = widget.elementUniqueKey(element);
    final GlobalKey anchorKey = _elementKeys.putIfAbsent(elementKey, () => GlobalKey());
    return GetBuilder<GroupedListLogic>(
      id: 'group::${widget.groupUniqueKey(group)}',
      global: false,
      init: logic,
      builder: (_) {
        return GetBuilder<GroupedListLogic>(
          id: 'element::$elementKey',
          global: false,
          init: logic,
          builder: (_) {
            bool isOpen = _groups[group] ?? false;
            return FadeSlideWidget(
              key: ValueKey(elementKey),
              show: isOpen && !_deletingElements.containsKey(elementKey),
              enableOpacityTransition: enableAnimation,
              enableSlideTransition: enableAnimation,
              child: KeyedSubtree(
                key: anchorKey,
                child: widget.elementBuilder(context, group, element, isOpen),
              ),
              afterAnimation: (bool show, bool isInit) {
                if (!show && !isInit) {
                  _deletingElements.remove(elementKey)?.complete();
                }
              },
            );
          },
        );
      },
    );
  }

  /// Scroll to [elementUniqueKey]. Opens the group if collapsed and waits until the row has layout height.
  Future<bool> ensureVisible(
    String elementUniqueKey, {
    double alignment = 0.15,
    Duration duration = const Duration(milliseconds: 280),
    double? groupHeaderExtent,
    double? elementExtent,
  }) async {
    G? group;
    for (final MapEntry<G, List<E>> entry in _group2Elements.entries) {
      if (entry.value.any((E e) => widget.elementUniqueKey(e) == elementUniqueKey)) {
        group = entry.key;
        break;
      }
    }
    if (group == null) {
      return false;
    }

    final G targetGroup = group;
    if (_groups[targetGroup] != true) {
      setState(() {
        _groups[targetGroup] = true;
      });
      logic.updateSafely(['group::${widget.groupUniqueKey(targetGroup)}']);
      await Future<void>.delayed(const Duration(milliseconds: 180));
      for (int i = 0; i < 4; i++) {
        await WidgetsBinding.instance.endOfFrame;
      }
    }

    final double headerExtent = groupHeaderExtent ?? widget.scrollGroupHeaderExtent;
    final double rowExtent = elementExtent ?? widget.scrollElementExtent;

    bool scrolled = false;
    final bool hasAnchorKey = _elementKeys.containsKey(elementUniqueKey);
    for (int attempt = 0; attempt < (hasAnchorKey ? 15 : 1) && !scrolled; attempt++) {
      await WidgetsBinding.instance.endOfFrame;
      final GlobalKey? key = _elementKeys[elementUniqueKey];
      final BuildContext? ctx = key?.currentContext;
      if (ctx != null) {
        final RenderObject? ro = ctx.findRenderObject();
        if (ro is RenderBox && ro.hasSize && ro.size.height > 8) {
          await Scrollable.ensureVisible(
            ctx,
            alignment: alignment,
            duration: attempt == 0 ? duration : Duration.zero,
            curve: Curves.easeOut,
          );
          scrolled = true;
          break;
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 40));
    }

    if (!scrolled && headerExtent > 0 && rowExtent > 0 && scrollController.hasClients) {
      final double? target = _estimateScrollOffsetForElement(elementUniqueKey, headerExtent, rowExtent);
      if (target != null) {
        await scrollController.animateTo(
          target.clamp(0.0, scrollController.position.maxScrollExtent),
          duration: duration,
          curve: Curves.easeOut,
        );
        scrolled = true;
      }
    }

    return scrolled;
  }

  double? _estimateScrollOffsetForElement(String elementUniqueKey, double groupHeaderExtent, double elementExtent) {
    double offset = 0;
    for (final G group in _groups.keys) {
      offset += groupHeaderExtent;
      if (_groups[group] == true) {
        final List<E> elements = _group2Elements[group] ?? [];
        for (final E element in elements) {
          if (widget.elementUniqueKey(element) == elementUniqueKey) {
            return offset;
          }
          offset += elementExtent;
        }
      }
    }
    return null;
  }

  Future<void> removeElement(E element) {
    final String elementKey = widget.elementUniqueKey(element);
    final G group = widget.elementGroup(element);
    final List<E>? groupElements = _group2Elements[group];
    final bool animated = (groupElements?.length ?? 0) <= maxGalleryNum4Animation || widget.scrollElementExtent <= 0;

    if (!animated) {
      groupElements?.remove(element);
      setState(() {});
      return Future<void>.value();
    }

    Completer<void> completer = Completer();
    _deletingElements[elementKey] = completer;

    groupElements!.remove(element);

    logic.update(['element::$elementKey']);
    return completer.future;
  }

  void toggleGroup(G group) {
    if (!_groups.containsKey(group)) {
      return;
    }
    setState(() {
      _groups[group] = !_groups[group]!;
    });
    logic.updateSafely(['group::${widget.groupUniqueKey(group)}']);
  }

  void expandGroup(G group) {
    if (!_groups.containsKey(group)) {
      return;
    }
    if (_groups[group] == true) {
      return;
    }
    setState(() {
      _groups[group] = true;
    });
    logic.updateSafely(['group::${widget.groupUniqueKey(group)}']);
  }

  bool isGroupExpanded(G group) => _groups[group] ?? false;

  void _initGroupsAndElements(GroupedList<G, E> widget) {
    this._groups.clear();
    this._group2Elements.clear();

    this._groups.addAll(widget.groups);
    this._group2Elements = widget.elements.groupListsBy<G>((e) => widget.elementGroup(e));
  }
}

class GroupedListController<G, E> {
  bool get isAttached => _groupedListState != null;

  _GroupedListState<G, E>? _groupedListState;

  void attach(_GroupedListState<G, E> state) {
    /// todo
    assert(_groupedListState == null);

    _groupedListState = state;
  }

  void detach() {
    assert(_groupedListState != null);

    _groupedListState = null;
  }

  Future<void> removeElement(E element) {
    assert(isAttached);

    return _groupedListState!.removeElement(element);
  }

  void toggleGroup(G group) {
    assert(isAttached);

    return _groupedListState!.toggleGroup(group);
  }

  void expandGroup(G group) {
    assert(isAttached);

    _groupedListState!.expandGroup(group);
  }

  bool isGroupExpanded(G group) {
    assert(isAttached);

    return _groupedListState!.isGroupExpanded(group);
  }

  Future<bool> ensureVisible(
    String elementUniqueKey, {
    double alignment = 0.15,
    Duration duration = const Duration(milliseconds: 280),
    double? groupHeaderExtent,
    double? elementExtent,
  }) {
    assert(isAttached);

    return _groupedListState!.ensureVisible(
      elementUniqueKey,
      alignment: alignment,
      duration: duration,
      groupHeaderExtent: groupHeaderExtent,
      elementExtent: elementExtent,
    );
  }
}

import 'dart:io';

import 'package:flutter/material.dart';

import '../../core_bridge.dart';
import '../../models.dart';

class LiveImage extends StatefulWidget {
  LiveImage({
    super.key,
    required this.repository,
    required this.source,
    required this.kind,
    required this.url,
    required this.placeholder,
    this.width,
    this.height,
    this.cacheWidth,
    this.excludeFromSemantics = false,
  }) : transform = SourceSite.byId(source).imageTransform;

  final AppRepository repository;
  final String source;
  final String kind;
  final String url;
  final Widget placeholder;
  final double? width;
  final double? height;
  final int? cacheWidth;
  final bool excludeFromSemantics;
  final bool transform;

  @override
  State<LiveImage> createState() => _LiveImageState();
}

class _LiveImageState extends State<LiveImage> {
  Future<String>? _path;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(LiveImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.transform != widget.transform ||
        oldWidget.repository != widget.repository ||
        oldWidget.source != widget.source ||
        oldWidget.kind != widget.kind ||
        oldWidget.url != widget.url) {
      _load();
    }
  }

  void _load() {
    _path = widget.transform
        ? widget.repository.liveImage(widget.source, widget.kind, widget.url)
        : null;
  }

  Widget _networkImage() => Image.network(
    widget.url,
    width: widget.width,
    height: widget.height,
    fit: BoxFit.cover,
    cacheWidth: widget.cacheWidth,
    excludeFromSemantics: widget.excludeFromSemantics,
    errorBuilder: (_, _, _) => widget.placeholder,
  );

  @override
  Widget build(BuildContext context) {
    if (_path == null) return _networkImage();
    return FutureBuilder<String>(
      future: _path,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done ||
            !snapshot.hasData) {
          return widget.placeholder;
        }
        final path = snapshot.data!;
        if (path.isEmpty) return _networkImage();
        return Image.file(
          File(path),
          width: widget.width,
          height: widget.height,
          fit: BoxFit.cover,
          cacheWidth: widget.cacheWidth,
          excludeFromSemantics: widget.excludeFromSemantics,
          errorBuilder: (_, _, _) => widget.placeholder,
        );
      },
    );
  }
}

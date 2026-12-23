import 'package:flutter/material.dart';
import 'package:minerva_app/models/news_item.dart';
import 'package:minerva_app/ui/app_colors.dart';

List<NewsItem> orderedNews(List<NewsItem> items) => [
  ...items.where((n) => n.pinned),
  ...items.where((n) => !n.pinned),
];

class ClubNews extends StatefulWidget {
  const ClubNews({
    super.key,
    required this.items,
    required this.unread,
    required this.onOpen,
    required this.onAll,
    required this.image,
    required this.dateLabel,
    required this.isUnread,
    this.onAdd,
  });
  final bool Function(NewsItem) isUnread;
  final List<NewsItem> items;
  final int unread;
  final ValueChanged<NewsItem> onOpen;
  final VoidCallback onAll;
  final VoidCallback? onAdd;
  final Widget Function(String) image;
  final String Function(DateTime) dateLabel;

  @override
  State<ClubNews> createState() => _ClubNewsState();
}

class _ClubNewsState extends State<ClubNews> {
  final _pages = PageController(keepPage: false);
  final _archive = ScrollController(keepScrollOffset: false);
  late List<NewsItem> _featured;
  late List<NewsItem> _older;
  int _index = 0;

  void _splitNews() {
    final newest = widget.items.isEmpty
        ? null
        : widget.items.reduce((a, b) => b.date.isAfter(a.date) ? b : a);
    _featured = [
      ...widget.items.where((item) => item.pinned),
      if (newest != null && !newest.pinned) newest,
    ];
    _older = widget.items
        .where((item) => !item.pinned && item != newest)
        .toList();
  }

  @override
  void initState() {
    super.initState();
    _splitNews();
  }

  @override
  void didUpdateWidget(ClubNews old) {
    super.didUpdateWidget(old);
    if (old.items == widget.items) return;
    final previous = _featured;
    _splitNews();
    final reset =
        previous.isEmpty ||
        _featured.isEmpty ||
        previous.first.id != _featured.first.id ||
        previous.first.pinned != _featured.first.pinned;
    final id = reset || _index >= previous.length ? null : previous[_index].id;
    final found = _featured.indexWhere((item) => item.id == id);
    _index = found < 0 ? 0 : found;
    if (_pages.hasClients && _featured.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _pages.hasClients) _pages.jumpToPage(_index);
      });
    }
  }

  @override
  void dispose() {
    _pages.dispose();
    _archive.dispose();
    super.dispose();
  }

  void _move(int index) => _pages.animateToPage(
    index,
    duration: const Duration(milliseconds: 240),
    curve: Curves.easeOut,
  );

  Widget _feature(int index) {
    final item = _featured[index];
    final hasPhoto = item.imageUrls.isNotEmpty;
    return Material(
      color: AppColors.darkBlue,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (hasPhoto) widget.image(item.imageUrls.first),
          if (hasPhoto)
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0x10001933), Color(0xE600142A)],
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                Row(
                  children: [
                    if (item.pinned)
                      const Padding(
                        padding: EdgeInsets.only(right: 5),
                        child: Icon(
                          Icons.push_pin,
                          size: 17,
                          color: AppColors.primary,
                          semanticLabel: 'Vastgezet',
                        ),
                      ),
                    if (widget.isUnread(item))
                      const Padding(
                        padding: EdgeInsets.only(right: 6),
                        child: Icon(
                          Icons.circle,
                          size: 9,
                          color: AppColors.primary,
                          semanticLabel: 'Nieuw',
                        ),
                      ),
                    Flexible(
                      child: Text(
                        '${item.category.label} · ${widget.dateLabel(item.date)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (item.links.any((l) => l.isPdf))
                      const Padding(
                        padding: EdgeInsets.only(left: 8),
                        child: Icon(
                          Icons.picture_as_pdf_outlined,
                          size: 18,
                          color: Colors.white,
                          semanticLabel: 'PDF bijgevoegd',
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  item.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 21,
                    height: 1.15,
                    color: Colors.white,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                if (!hasPhoto && item.body.trim().isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    item.body,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white70,
                      fontSize: 14,
                      height: 1.3,
                    ),
                  ),
                ],
              ],
            ),
          ),
          Material(
            color: Colors.transparent,
            child: InkWell(onTap: () => widget.onOpen(item)),
          ),
        ],
      ),
    );
  }

  Widget _row(int index) {
    final item = _older[index];
    return InkWell(
      onTap: () => widget.onOpen(item),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: SizedBox(
                width: 76,
                height: 52,
                child: item.imageUrls.isNotEmpty
                    ? widget.image(item.imageUrls.first)
                    : ColoredBox(
                        color: const Color(0xffeaf1f7),
                        child: Icon(
                          item.links.any((l) => l.isPdf)
                              ? Icons.picture_as_pdf_outlined
                              : Icons.newspaper_outlined,
                          color: AppColors.darkBlue,
                        ),
                      ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      if (widget.isUnread(item))
                        const Padding(
                          padding: EdgeInsets.only(right: 5),
                          child: Icon(
                            Icons.circle,
                            size: 8,
                            color: AppColors.primary,
                            semanticLabel: 'Nieuw',
                          ),
                        ),
                      Expanded(
                        child: Text(
                          item.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 15,
                            color: AppColors.onBackground,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    widget.dateLabel(item.date),
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            const Icon(
              Icons.chevron_right,
              color: AppColors.darkBlue,
              size: 20,
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final count = _featured.length;
    final scale = MediaQuery.textScalerOf(context).scale(21) / 21;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Wrap(
              spacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                const Text(
                  'Clubnieuws',
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    color: AppColors.darkBlue,
                  ),
                ),
                if (widget.unread > 0)
                  Text(
                    '● ${widget.unread} nieuw',
                    style: const TextStyle(
                      fontSize: 13,
                      color: AppColors.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
              ],
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (widget.onAdd != null)
                  IconButton(
                    tooltip: 'Nieuwsbericht toevoegen',
                    onPressed: widget.onAdd,
                    icon: const Icon(
                      Icons.add_circle_outline,
                      color: AppColors.primary,
                    ),
                  ),
                TextButton.icon(
                  onPressed: widget.onAll,
                  iconAlignment: IconAlignment.end,
                  style: TextButton.styleFrom(
                    foregroundColor: AppColors.darkBlue,
                    padding: EdgeInsets.zero,
                  ),
                  label: const Text('Al het nieuws'),
                  icon: const Icon(Icons.chevron_right, size: 18),
                ),
              ],
            ),
          ],
        ),
        if (count == 0)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 16),
            child: Text('Nog geen nieuwsberichten'),
          )
        else ...[
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: SizedBox(
              height: 196 * scale.clamp(1.0, double.infinity),
              child: PageView.builder(
                controller: _pages,
                itemCount: count,
                onPageChanged: (i) => setState(() => _index = i),
                itemBuilder: (_, i) => _feature(i),
              ),
            ),
          ),
          if (count > 1)
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                IconButton(
                  tooltip: 'Vorig bericht',
                  onPressed: _index == 0 ? null : () => _move(_index - 1),
                  icon: const Icon(Icons.chevron_left),
                ),
                Text(
                  '${_index + 1} van $count',
                  style: const TextStyle(
                    color: AppColors.darkBlue,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                IconButton(
                  tooltip: 'Volgend bericht',
                  onPressed: _index == count - 1
                      ? null
                      : () => _move(_index + 1),
                  icon: const Icon(Icons.chevron_right),
                ),
              ],
            ),
          if (_older.isNotEmpty) ...[
            const Divider(height: 1),
            if (_older.length <= 2)
              for (var i = 0; i < _older.length; i++) ...[
                if (i > 0) const Divider(height: 1),
                _row(i),
              ]
            else
              SizedBox(
                height: 178 * scale.clamp(1.0, double.infinity),
                child: Scrollbar(
                  controller: _archive,
                  thumbVisibility: true,
                  child: ListView.separated(
                    controller: _archive,
                    primary: false,
                    padding: const EdgeInsets.only(right: 10),
                    itemCount: _older.length,
                    itemBuilder: (_, i) => _row(i),
                    separatorBuilder: (_, _) => const Divider(height: 1),
                  ),
                ),
              ),
          ],
        ],
      ],
    );
  }
}

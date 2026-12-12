import 'dart:async';

import 'package:flutter/material.dart';

import '../../../core/network/api_messages.dart';
import '../../../core/network/pawcare_api.dart';
import '../../../core/state/customer_data_refresh.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/provider_cover.dart';
import '../../../core/widgets/ui.dart';
import '../../chat/presentation/conversation_screen.dart';
import '../../profile/presentation/address_location_screen.dart';
import '../provider_availability_meta.dart';
import 'discovery_state.dart';
import 'provider_detail_screen.dart';

class DiscoveryScreen extends StatefulWidget {
  const DiscoveryScreen({super.key, required this.api, required this.state});
  final PawCareApi api;
  final DiscoveryState state;
  @override
  State<DiscoveryScreen> createState() => _DiscoveryScreenState();
}

class _DiscoveryScreenState extends State<DiscoveryScreen> {
  late Future<_DiscoveryData> _data;
  _DiscoveryData? _cachedData;
  bool _loadedNearestOnce = false;
  int _seenProvidersVersion = 0;
  int _seenProfileVersion = 0;
  late final TextEditingController _search;
  late final FocusNode _focus;
  Timer? _debounce;
  int _request = 0;

  @override
  void initState() {
    super.initState();
    _seenProvidersVersion =
        CustomerDataRefresh.instance.version(CustomerResource.providers);
    _seenProfileVersion =
        CustomerDataRefresh.instance.version(CustomerResource.profile);
    CustomerDataRefresh.instance.addListener(_onCustomerDataChanged);
    _search = TextEditingController(text: widget.state.query)
      ..addListener(_onInputMetaChanged);
    _focus = FocusNode()..addListener(_onInputMetaChanged);
    _reload();
    widget.state.addListener(_stateChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (widget.state.query.isNotEmpty && mounted) {
        _focus.requestFocus();
      }
    });
  }

  @override
  void dispose() {
    CustomerDataRefresh.instance.removeListener(_onCustomerDataChanged);
    widget.state.removeListener(_stateChanged);
    _search.removeListener(_onInputMetaChanged);
    _focus.removeListener(_onInputMetaChanged);
    _debounce?.cancel();
    _search.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _onCustomerDataChanged() {
    final nextProviders =
        CustomerDataRefresh.instance.version(CustomerResource.providers);
    final nextProfile =
        CustomerDataRefresh.instance.version(CustomerResource.profile);
    if (nextProviders != _seenProvidersVersion ||
        nextProfile != _seenProfileVersion) {
      _seenProvidersVersion = nextProviders;
      _seenProfileVersion = nextProfile;
      _loadedNearestOnce = false;
      if (mounted) {
        setState(_reload);
      }
    }
  }

  void _onInputMetaChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  void _stateChanged() {
    if (_search.text != widget.state.query) {
      _search.value = TextEditingValue(
        text: widget.state.query,
        selection: TextSelection.collapsed(offset: widget.state.query.length),
      );
    }
    if (mounted) {
      setState(() {});
    }
  }

  void _reload() {
    final token = ++_request;
    _data = _load(token);
  }

  Future<_DiscoveryData> _load(int token) async {
    final isNearest = widget.state.filter == DiscoveryFilter.nearby;
    final values = await Future.wait([
      widget.api.list(isNearest
          ? '/providers?status=APPROVED&sort=NEAREST'
          : '/providers'),
      widget.api.list('/services'),
      widget.api.list('/reviews'),
    ]);
    if (token != _request) {
      throw StateError('stale discovery response');
    }
    final result = _DiscoveryData(values[0], values[1], values[2]);
    _cachedData = result;
    if (isNearest) {
      _loadedNearestOnce = true;
    }
    return result;
  }

  Future<void> _refresh() async {
    _loadedNearestOnce = false;
    setState(_reload);
    try {
      await _data;
    } catch (_) {}
  }

  void _changedQuery(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () {
      if (mounted) {
        widget.state.setQuery(value);
      }
    });
  }

  void _clearSearch() {
    _debounce?.cancel();
    _search.clear();
    widget.state.setQuery('');
  }

  bool _profileHasAddress(Map<String, dynamic> profile) {
    for (final key in const ['address', 'addressLine1', 'address_line1']) {
      final raw = '${profile[key] ?? ''}'.trim();
      if (raw.isNotEmpty && raw.toLowerCase() != 'to be completed') {
        return true;
      }
    }
    return false;
  }

  Future<void> _chooseFilter(DiscoveryFilter value) async {
    if (value == widget.state.filter) {
      return;
    }
    if (value == DiscoveryFilter.nearby) {
      try {
        final raw = await widget.api.get('/auth/me');
        final profile = Map<String, dynamic>.from(raw as Map);
        if (!_profileHasAddress(profile)) {
          if (mounted) {
            _addressCta(profile);
          }
          return;
        }
        widget.state.setFilter(value);
        if (mounted) {
          if (!_loadedNearestOnce || _cachedData == null) {
            setState(_reload);
          } else {
            setState(() {});
          }
        }
      } catch (_) {
        if (mounted) {
          _addressCta({});
        }
      }
      return;
    }
    if (value == DiscoveryFilter.newest) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
              'Chưa thể sắp xếp mới nhất vì API chưa trả ngày duyệt đối tác.'),
        ),
      );
      return;
    }
    widget.state.setFilter(value);
    if (mounted) {
      if (_cachedData == null) {
        setState(_reload);
      } else {
        setState(() {});
      }
    }
  }

  void _addressCta(Map<String, dynamic> profile) {
    showDialog<void>(
        context: context,
        builder: (dialog) => AlertDialog(
              title: const Text('Cần địa chỉ để tính khoảng cách'),
              content: const Text(
                  'Hãy cập nhật địa chỉ của bạn để PawCare tính khoảng cách và lọc các cơ sở gần nhất.'),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(dialog),
                    child: const Text('Để sau')),
                FilledButton(
                    onPressed: () {
                      Navigator.pop(dialog);
                      Navigator.of(context).push(MaterialPageRoute(
                          builder: (_) => AddressLocationScreen(
                              api: widget.api,
                              profile: profile,
                              onUpdated: (_) {
                                _loadedNearestOnce = false;
                                widget.state.setFilter(DiscoveryFilter.nearby);
                                if (mounted) {
                                  setState(_reload);
                                }
                              })));
                    },
                    child: const Text('Cập nhật địa chỉ'))
              ],
            ));
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final hasSearchText =
        _search.text.isNotEmpty || widget.state.query.isNotEmpty;
    final labels = <DiscoveryFilter, String>{
      DiscoveryFilter.all: 'Tất cả',
      DiscoveryFilter.nearby: 'Gần tôi',
      DiscoveryFilter.topRated: 'Đánh giá cao',
      DiscoveryFilter.newest: 'Mới',
    };
    return Scaffold(
      body: LiquidAmbientBackground(
        child: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Khám phá dịch vụ',
                      style: Theme.of(context)
                          .textTheme
                          .headlineSmall
                          ?.copyWith(fontWeight: FontWeight.w900),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Tìm spa, bác sĩ và khách sạn tốt nhất cho bé',
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                    const SizedBox(height: 14),
                    // Single unified search surface: one background, one border, one radius.
                    AnimatedContainer(
                      key: const ValueKey('discovery-search-box'),
                      duration: const Duration(milliseconds: 160),
                      decoration: BoxDecoration(
                        color: isDark
                            ? AppColors.darkSurface.withValues(alpha: 0.92)
                            : Colors.white.withValues(alpha: 0.96),
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(
                          color: _focus.hasFocus
                              ? AppColors.teal
                              : (isDark
                                  ? const Color(0xFF334155)
                                  : const Color(0xFFD5E2EA)),
                          width: _focus.hasFocus ? 1.5 : 1.1,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: (isDark
                                    ? Colors.black
                                    : const Color(0xFF163832))
                                .withValues(alpha: isDark ? 0.22 : 0.05),
                            blurRadius: 16,
                            offset: const Offset(0, 4),
                          ),
                        ],
                      ),
                      child: TextField(
                        key: const ValueKey('discovery-search'),
                        controller: _search,
                        focusNode: _focus,
                        onChanged: _changedQuery,
                        textInputAction: TextInputAction.search,
                        decoration: InputDecoration(
                          hintText: 'Tìm dịch vụ, đối tác, khu vực...',
                          filled: false,
                          fillColor: Colors.transparent,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 13,
                          ),
                          prefixIcon: const Icon(
                            Icons.search_rounded,
                            color: AppColors.teal,
                            size: 22,
                          ),
                          suffixIcon: !hasSearchText
                              ? null
                              : IconButton(
                                  tooltip: 'Xóa tìm kiếm',
                                  icon: const Icon(
                                    Icons.close_rounded,
                                    size: 20,
                                  ),
                                  onPressed: _clearSearch,
                                ),
                          border: InputBorder.none,
                          enabledBorder: InputBorder.none,
                          focusedBorder: InputBorder.none,
                          disabledBorder: InputBorder.none,
                          errorBorder: InputBorder.none,
                          focusedErrorBorder: InputBorder.none,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              SizedBox(
                height: 42,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  children: labels.entries
                      .map(
                        (entry) => Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: FilterChip(
                            label: Text(entry.value),
                            selected: widget.state.filter == entry.key,
                            onSelected: (_) => _chooseFilter(entry.key),
                            avatar: entry.key == DiscoveryFilter.nearby
                                ? Icon(
                                    widget.state.filter ==
                                            DiscoveryFilter.nearby
                                        ? Icons.near_me_rounded
                                        : Icons.location_on_outlined,
                                    size: 16,
                                  )
                                : null,
                          ),
                        ),
                      )
                      .toList(),
                ),
              ),
              if (widget.state.hasActiveFilter)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          _activeText(),
                          style: const TextStyle(
                            color: AppColors.teal,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      TextButton(
                        onPressed: widget.state.clear,
                        child: const Text('Xóa lọc'),
                      ),
                    ],
                  ),
                ),
              Expanded(
                child: FutureBuilder<_DiscoveryData>(
                  future: _data,
                  builder: (context, snapshot) {
                    if (snapshot.connectionState != ConnectionState.done &&
                        _cachedData == null) {
                      return const Center(child: CircularProgressIndicator());
                    }
                    if (snapshot.hasError && _cachedData == null) {
                      return _StateMessage(
                        text: ApiMessages.friendly(snapshot.error),
                        action: _refresh,
                      );
                    }
                    final activeData = snapshot.data ?? _cachedData!;
                    final isRefreshing =
                        snapshot.connectionState != ConnectionState.done;
                    final providers = _filtered(activeData);
                    final allUnresolvedInNearby =
                        widget.state.filter == DiscoveryFilter.nearby &&
                            providers.isNotEmpty &&
                            providers.every((p) => _parseDistanceKm(p) == null);
                    return RefreshIndicator(
                      onRefresh: _refresh,
                      child: providers.isEmpty
                          ? ListView(
                              physics: const AlwaysScrollableScrollPhysics(),
                              children: const [
                                SizedBox(height: 150),
                                Center(
                                  child: Text(
                                    'Không tìm thấy đối tác phù hợp. Hãy xóa bớt bộ lọc.',
                                  ),
                                ),
                              ],
                            )
                          : Column(
                              children: [
                                if (isRefreshing)
                                  const LinearProgressIndicator(minHeight: 2),
                                if (allUnresolvedInNearby && !isRefreshing)
                                  Padding(
                                    padding:
                                        const EdgeInsets.fromLTRB(20, 8, 20, 2),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 12,
                                        vertical: 8,
                                      ),
                                      decoration: BoxDecoration(
                                        color: AppColors.teal
                                            .withValues(alpha: isDark ? 0.16 : 0.08),
                                        borderRadius: BorderRadius.circular(12),
                                        border: Border.all(
                                          color: AppColors.teal.withValues(
                                            alpha: isDark ? 0.34 : 0.22,
                                          ),
                                        ),
                                      ),
                                      child: Row(
                                        children: [
                                          const Icon(
                                            Icons.info_outline_rounded,
                                            size: 16,
                                            color: AppColors.teal,
                                          ),
                                          const SizedBox(width: 8),
                                          Expanded(
                                            child: Text(
                                              'Chưa xác định được khoảng cách lúc này. Danh sách cơ sở vẫn hiển thị đầy đủ.',
                                              style: TextStyle(
                                                fontSize: 12.5,
                                                fontWeight: FontWeight.w600,
                                                color: isDark
                                                    ? const Color(0xFFC6DFE5)
                                                    : const Color(0xFF1E4E4B),
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                Expanded(
                                  child: ListView.separated(
                                    physics:
                                        const AlwaysScrollableScrollPhysics(),
                                    padding: const EdgeInsets.fromLTRB(
                                      20,
                                      10,
                                      20,
                                      116,
                                    ),
                                    itemCount: providers.length,
                                    separatorBuilder: (_, __) =>
                                        const SizedBox(height: 14),
                                    itemBuilder: (_, index) => _ProviderCard(
                                      provider: providers[index],
                                      api: widget.api,
                                      reviews: activeData.reviews,
                                      services: activeData.services,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _activeText() {
    final parts = <String>[];
    if (widget.state.query.isNotEmpty) {
      parts.add('“${widget.state.query}”');
    }
    if (widget.state.category != null) {
      parts.add(widget.state.category!);
    }
    if (widget.state.filter == DiscoveryFilter.nearby) {
      parts.add('Gần tôi');
    }
    if (widget.state.filter == DiscoveryFilter.topRated) {
      parts.add('Đánh giá cao');
    }
    if (widget.state.filter == DiscoveryFilter.newest) {
      parts.add('Mới');
    }
    return 'Đang áp dụng: ${parts.join(' · ')}';
  }

  List<Map<String, dynamic>> _filtered(_DiscoveryData data) {
    final query = widget.state.query.toLowerCase();
    final category = widget.state.category?.toLowerCase();
    final rows = data.providers.where((provider) {
      final services = data.services.where(
        (s) => '${s['provider_id'] ?? s['providerId']}' == '${provider['id']}',
      );
      final text =
          '${provider['name']} ${provider['service_area']} ${provider['address']} ${services.map((s) => '${s['name']} ${s['category_name'] ?? ''}').join(' ')}'
              .toLowerCase();
      return text.contains(query) &&
          (category == null ||
              services.any(
                (s) => '${s['name']} ${s['category_name'] ?? ''}'
                    .toLowerCase()
                    .contains(category),
              ));
    }).toList();
    if (widget.state.filter == DiscoveryFilter.nearby) {
      final indexed = rows.asMap().entries.toList();
      indexed.sort((a, b) {
        final da = _parseDistanceKm(a.value);
        final db = _parseDistanceKm(b.value);
        if (da == null && db == null) return a.key.compareTo(b.key);
        if (da == null) return 1;
        if (db == null) return -1;
        final cmp = da.compareTo(db);
        return cmp != 0 ? cmp : a.key.compareTo(b.key);
      });
      return indexed.map((entry) => entry.value).toList();
    }
    if (widget.state.filter == DiscoveryFilter.topRated) {
      rows.sort(
        (a, b) =>
            (ProviderRating.fromMap(b, reviews: data.reviews).average ?? -1)
                .compareTo(
          ProviderRating.fromMap(a, reviews: data.reviews).average ?? -1,
        ),
      );
    }
    return rows;
  }
}

double? _parseDistanceKm(Map<String, dynamic> provider) {
  final rawDistance = provider['distance_km'] ?? provider['distanceKm'];
  final parsed = rawDistance is num
      ? rawDistance.toDouble()
      : double.tryParse('${rawDistance ?? ''}');
  if (parsed == null || !parsed.isFinite || parsed < 0) {
    return null;
  }
  return parsed;
}

class _DiscoveryData {
  const _DiscoveryData(this.providers, this.services, this.reviews);
  final List<Map<String, dynamic>> providers, services, reviews;
}

class _ProviderCard extends StatelessWidget {
  const _ProviderCard({
    required this.provider,
    required this.api,
    required this.reviews,
    required this.services,
  });
  final Map<String, dynamic> provider;
  final PawCareApi api;
  final List<Map<String, dynamic>> reviews;
  final List<Map<String, dynamic>> services;

  void _openDetail(BuildContext context, Map<String, dynamic> detail) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ProviderDetailScreen(
          api: api,
          provider: detail.map((k, v) => MapEntry(k, '${v ?? ''}')),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final rating = ProviderRating.fromMap(provider, reviews: reviews);
    final detail = <String, dynamic>{
      ...provider,
      'averageRating': rating.average ?? '',
      'reviewCount': rating.count ?? 0,
    };
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final providerId = int.tryParse('${provider['id']}') ?? 0;

    final allTags = services
        .where((item) =>
            '${item['provider_id'] ?? item['providerId']}' ==
            '${provider['id']}')
        .map((item) => '${item['category_name'] ?? item['name'] ?? ''}'.trim())
        .where((item) => item.isNotEmpty)
        .toSet()
        .toList();
    final visibleTags = allTags.take(3).toList();
    final extraTagCount = allTags.length - visibleTags.length;

    final cover = resolveProviderCoverUrl(api, provider);
    final coverAlignment = resolveProviderCoverAlignment(provider);
    final distanceKm = _parseDistanceKm(provider);
    final distanceLabel = distanceKm != null
        ? 'Cách bạn khoảng ${distanceKm.toStringAsFixed(1)} km'
        : 'Chưa xác định khoảng cách';

    final areaText =
        '${provider['service_area'] ?? provider['address'] ?? ''}'.trim();
    final displayArea =
        areaText.isEmpty ? 'Đang cập nhật khu vực' : areaText;
    final availabilityMeta = ProviderAvailabilityMeta.fromMap(provider);

    return LiquidGlassCard(
      radius: 22,
      padding: EdgeInsets.zero,
      tintColor: isDark
          ? AppColors.darkSurface.withValues(alpha: 0.88)
          : Colors.white.withValues(alpha: 0.94),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Primary card tap target: opens ProviderDetailScreen.
          InkWell(
            key: ValueKey('open-provider-${provider['id']}'),
            borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
            onTap: () => _openDetail(context, detail),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  height: 142,
                  width: double.infinity,
                  child: ProviderCoverBanner(
                    url: cover,
                    height: 142,
                    alignment: coverAlignment,
                    borderRadius: const BorderRadius.vertical(
                      top: Radius.circular(21),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 13, 16, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${provider['name'] ?? 'Đối tác PawCare'}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 16.5,
                          height: 1.25,
                          letterSpacing: -0.2,
                          color: onSurface,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          Icon(
                            Icons.location_on_outlined,
                            size: 15,
                            color: isDark
                                ? const Color(0xFF9CBAC3)
                                : const Color(0xFF64748B),
                          ),
                          const SizedBox(width: 4),
                          Expanded(
                            child: Text(
                              displayArea,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13,
                                color: isDark
                                    ? const Color(0xFFCBD5E1)
                                    : const Color(0xFF475569),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 5),
                      Row(
                        children: [
                          Icon(
                            distanceKm != null
                                ? Icons.near_me_rounded
                                : Icons.location_searching_rounded,
                            size: 14,
                            color: distanceKm != null
                                ? AppColors.teal
                                : (isDark
                                    ? const Color(0xFF94A3B8)
                                    : const Color(0xFF64748B)),
                          ),
                          const SizedBox(width: 5),
                          Expanded(
                            child: Text(
                              distanceLabel,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: distanceKm != null
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                                color: distanceKm != null
                                    ? AppColors.teal
                                    : (isDark
                                        ? const Color(0xFF94A3B8)
                                        : const Color(0xFF64748B)),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 9),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          _RatingBadge(rating: rating),
                          if (availabilityMeta.typeBadgeLabel != null)
                            _ServiceTag(
                              label: availabilityMeta.typeBadgeLabel!,
                              muted: true,
                            ),
                          if (availabilityMeta.acceptingBadgeLabel != null)
                            _AcceptingStatusBadge(meta: availabilityMeta),
                          ...visibleTags.map((tag) => _ServiceTag(label: tag)),
                          if (extraTagCount > 0)
                            _ServiceTag(
                              label: '+$extraTagCount dịch vụ',
                              muted: true,
                            ),
                          if (visibleTags.isEmpty)
                            const _ServiceTag(
                              label: 'Đang cập nhật dịch vụ',
                              muted: true,
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Divider(
            height: 1,
            thickness: 1,
            color: isDark
                ? Colors.white.withValues(alpha: 0.08)
                : const Color(0xFFE6EEF4),
          ),
          // Separated bottom bar: left opens detail, right opens direct chat.
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
            child: Row(
              children: [
                Expanded(
                  child: InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: () => _openDetail(context, detail),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 8,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Text(
                              'Xem chi tiết',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                                color: isDark
                                    ? const Color(0xFF9CBAC3)
                                    : const Color(0xFF475569),
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          Icon(
                            Icons.arrow_forward_rounded,
                            size: 15,
                            color: isDark
                                ? const Color(0xFF9CBAC3)
                                : const Color(0xFF64748B),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                OutlinedButton.icon(
                  key: ValueKey('chat-provider-${provider['id']}'),
                  onPressed: () =>
                      openDirectConversation(context, api, providerId),
                  icon: const Icon(
                    Icons.chat_bubble_outline_rounded,
                    size: 16,
                  ),
                  label: const Text('Nhắn tin'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.teal,
                    backgroundColor: AppColors.teal.withValues(
                      alpha: isDark ? 0.16 : 0.08,
                    ),
                    side: BorderSide(
                      color: AppColors.teal.withValues(
                        alpha: isDark ? 0.42 : 0.28,
                      ),
                    ),
                    minimumSize: const Size(104, 38),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    textStyle: const TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 13,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _RatingBadge extends StatelessWidget {
  const _RatingBadge({required this.rating});
  final ProviderRating rating;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final hasRating = rating.average != null && (rating.count ?? 0) > 0;
    if (!hasRating) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: isDark ? const Color(0xFF1E293B) : const Color(0xFFF1F5F9),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: isDark ? const Color(0xFF334155) : const Color(0xFFE2E8F0),
          ),
        ),
        child: Text(
          rating.label,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
            color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B),
          ),
        ),
      );
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: const Color(0xFFF59E0B).withValues(alpha: isDark ? 0.2 : 0.14),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.star_rounded, color: Color(0xFFF59E0B), size: 14),
          const SizedBox(width: 3),
          Text(
            rating.label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w800,
              color: isDark ? const Color(0xFFFDE68A) : const Color(0xFF92400E),
            ),
          ),
        ],
      ),
    );
  }
}

class _ServiceTag extends StatelessWidget {
  const _ServiceTag({required this.label, this.muted = false});
  final String label;
  final bool muted;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 168),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: muted
              ? (isDark ? const Color(0xFF1E293B) : const Color(0xFFF1F5F9))
              : AppColors.teal.withValues(alpha: isDark ? 0.2 : 0.11),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
            color: muted
                ? (isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B))
                : AppColors.teal,
          ),
        ),
      ),
    );
  }
}

class _StateMessage extends StatelessWidget {
  const _StateMessage({required this.text, required this.action});
  final String text;
  final Future<void> Function() action;
  @override
  Widget build(BuildContext context) => Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.cloud_off_outlined, size: 44),
            const SizedBox(height: 10),
            Text(text, textAlign: TextAlign.center),
            TextButton(onPressed: action, child: const Text('Thử lại')),
          ],
        ),
      );
}


class _AcceptingStatusBadge extends StatelessWidget {
  const _AcceptingStatusBadge({required this.meta});
  final ProviderAvailabilityMeta meta;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final closed = meta.isClosed;
    final fg = closed
        ? (isDark ? const Color(0xFFFBBF24) : const Color(0xFFB45309))
        : (isDark ? const Color(0xFF34D399) : const Color(0xFF047857));
    final bg = closed
        ? const Color(0xFFF59E0B).withValues(alpha: isDark ? 0.18 : 0.12)
        : const Color(0xFF10B981).withValues(alpha: isDark ? 0.18 : 0.12);
    final border = closed
        ? const Color(0xFFF59E0B).withValues(alpha: isDark ? 0.36 : 0.26)
        : const Color(0xFF10B981).withValues(alpha: isDark ? 0.36 : 0.26);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(color: fg, shape: BoxShape.circle),
          ),
          const SizedBox(width: 5),
          Text(
            meta.acceptingBadgeLabel ?? '',
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              color: fg,
            ),
          ),
        ],
      ),
    );
  }
}

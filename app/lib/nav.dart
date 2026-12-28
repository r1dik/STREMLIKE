import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'screens/details_screen.dart';
import 'screens/streams_screen.dart';
import 'settings.dart';

/// Lets pages know when another page covers them (e.g. to pause a trailer).
final routeObserver = RouteObserver<ModalRoute<void>>();

Future<void> openDetails(BuildContext context, String type, String id, {int? season}) async {
  await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => DetailsScreen(type: type, id: id, season: season)));
  if (context.mounted) context.read<AppState>().bumpHistory();
}

Future<void> openStreams(BuildContext context,
    {required String type, required String metaId, required String videoId}) async {
  await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => StreamsScreen(type: type, metaId: metaId, videoId: videoId)));
  if (context.mounted) context.read<AppState>().bumpHistory();
}


/// Asks the main screen to show a tab (0 Home, 1 Browse, 2 Search, ...).
final ValueNotifier<int?> shellTab = ValueNotifier(null);

/// Text to search for, from voice or from a phone ("Search on TV").
final ValueNotifier<String?> searchRequest = ValueNotifier(null);

/// Opens Search with [query] filled in.
void requestSearch(String query) {
  shellTab.value = 2;
  searchRequest.value = query;
}

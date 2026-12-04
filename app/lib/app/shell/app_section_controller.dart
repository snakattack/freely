import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:freely/app/shell/app_section.dart';

final appSectionProvider = NotifierProvider<AppSectionController, AppSection>(
  AppSectionController.new,
);

class AppSectionController extends Notifier<AppSection> {
  @override
  AppSection build() => AppSection.home;

  AppSection get section => state;

  set section(AppSection section) => state = section;
}

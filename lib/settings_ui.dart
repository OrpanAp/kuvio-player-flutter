import 'package:flutter/material.dart';

import 'eq.dart';
import 'prefs.dart';
import 'visualizer.dart';

String powerLabel(PowerMode m) => switch (m) {
      PowerMode.balanced => 'Balanced',
      PowerMode.saver => 'Battery saver',
      PowerMode.performance => 'Performance',
    };

Future<void> _sheet(BuildContext context, Widget Function(ScrollController) body) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    backgroundColor: const Color(0xFF14141C),
    builder: (ctx) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.78,
      minChildSize: 0.4,
      maxChildSize: 0.95,
      builder: (ctx, controller) => body(controller),
    ),
  );
}

Widget _title(String t) => Padding(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
      child: Text(t,
          style: TextStyle(
              fontSize: 12,
              letterSpacing: 0.8,
              fontWeight: FontWeight.w700,
              color: Colors.white.withAlpha(140))),
    );

Widget _swatches(List<Color> colors, Color selected, void Function(Color) onPick) {
  return Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: Wrap(
      spacing: 10,
      runSpacing: 10,
      children: [
        for (final c in colors)
          GestureDetector(
            onTap: () => onPick(c),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: c,
                shape: BoxShape.circle,
                border: Border.all(
                  color: c.toARGB32() == selected.toARGB32()
                      ? Colors.white
                      : Colors.white.withAlpha(30),
                  width: c.toARGB32() == selected.toARGB32() ? 3 : 1,
                ),
              ),
              child: c.toARGB32() == selected.toARGB32()
                  ? Icon(Icons.check_rounded,
                      size: 20,
                      color: ThemeData.estimateBrightnessForColor(c) ==
                              Brightness.dark
                          ? Colors.white
                          : Colors.black87)
                  : null,
            ),
          ),
      ],
    ),
  );
}

Widget _segmented(List<String> labels, int value, void Function(int) onPick) {
  return Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: SegmentedButton<int>(
      showSelectedIcon: false,
      segments: [
        for (var i = 0; i < labels.length; i++)
          ButtonSegment<int>(value: i, label: Text(labels[i])),
      ],
      selected: {value},
      onSelectionChanged: (s) => onPick(s.first),
    ),
  );
}

// ---------------------------------------------------------------------
//  Customize player: colours, controls, music curves
// ---------------------------------------------------------------------
Future<void> showCustomizeSheet(BuildContext context) {
  return _sheet(context, (scroll) {
    return ListenableBuilder(
      listenable: uiPrefs,
      builder: (context, _) {
        final p = uiPrefs;
        final hsv = HSVColor.fromColor(p.accent);
        return ListView(
          controller: scroll,
          padding: const EdgeInsets.only(bottom: 30),
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 0, 20, 0),
              child: Text('Customize player',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
            ),
            _title('MAIN COLOR'),
            _swatches(kAccentChoices, p.accent,
                (c) => p.update(() => p.accent = c)),
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 6, 8, 0),
              child: Row(
                children: [
                  const SizedBox(width: 8),
                  Icon(Icons.color_lens_rounded,
                      size: 18, color: Colors.white.withAlpha(150)),
                  Expanded(
                    child: Slider(
                      min: 0,
                      max: 360,
                      value: hsv.hue,
                      onChanged: (h) => p.update(() => p.accent =
                          HSVColor.fromAHSV(1, h, 0.55, 1.0).toColor()),
                    ),
                  ),
                ],
              ),
            ),
            _title('ICON COLOR'),
            _swatches(kIconChoices, p.iconColor,
                (c) => p.update(() => p.iconColor = c)),
            _title('PLAY BUTTON'),
            _segmented(['Filled', 'Ring', 'Plain'], p.playStyle,
                (v) => p.update(() => p.playStyle = v)),
            _title('TIMELINE'),
            _segmented(['Thin', 'Medium', 'Bold'], p.timeline,
                (v) => p.update(() => p.timeline = v)),
            _title('BUTTONS ON THE PLAYER'),
            for (final e in <(String, bool, void Function(bool))>[
              ('Lock', p.showLock, (bool v) => p.showLock = v),
              ('Rotate', p.showRotate, (bool v) => p.showRotate = v),
              ('Back 5 seconds', p.showBack5, (bool v) => p.showBack5 = v),
              ('Forward 5 seconds', p.showFwd5, (bool v) => p.showFwd5 = v),
              ('Picture fit', p.showFit, (bool v) => p.showFit = v),
              ('Fullscreen', p.showFullscreen, (bool v) => p.showFullscreen = v),
            ])
              SwitchListTile(
                dense: true,
                title: Text(e.$1),
                value: e.$2,
                onChanged: (v) => p.update(() => e.$3(v)),
              ),
            _title('MUSIC CURVES'),
            SwitchListTile(
              dense: true,
              title: const Text('Show music curves'),
              subtitle: const Text(
                  'Under the timeline in video, over the picture in audio mode'),
              value: p.vizOn,
              onChanged: (v) => p.update(() => p.vizOn = v),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  for (var i = 0; i < kVizStyleNames.length; i++)
                    ChoiceChip(
                      label: Text(kVizStyleNames[i]),
                      selected: p.vizStyle == i,
                      onSelected: (_) => p.update(() => p.vizStyle = i),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            SizedBox(
              height: 66,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                itemCount: kPaletteNames.length,
                separatorBuilder: (_, __) => const SizedBox(width: 12),
                itemBuilder: (_, i) => GestureDetector(
                  onTap: () => p.update(() => p.vizPalette = i),
                  child: Column(
                    children: [
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 180),
                        width: 70,
                        height: 38,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(10),
                          gradient: LinearGradient(colors: p.paletteColors(i)),
                          border: Border.all(
                              color: p.vizPalette == i
                                  ? Colors.white
                                  : Colors.transparent,
                              width: 2),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(kPaletteNames[i],
                          style: TextStyle(
                              fontSize: 11,
                              color: Colors.white.withAlpha(
                                  p.vizPalette == i ? 255 : 150))),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 18),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: OutlinedButton.icon(
                onPressed: p.resetLook,
                icon: const Icon(Icons.restart_alt_rounded),
                label: const Text('Reset to default look'),
              ),
            ),
          ],
        );
      },
    );
  });
}

// ---------------------------------------------------------------------
//  Equalizer
// ---------------------------------------------------------------------
String _hz(int f) => f >= 1000 ? '${f ~/ 1000}k' : '$f';

Future<void> showEqSheet(BuildContext context) {
  return _sheet(context, (scroll) {
    return ListenableBuilder(
      listenable: uiPrefs,
      builder: (context, _) {
        final p = uiPrefs;
        return ListView(
          controller: scroll,
          padding: const EdgeInsets.only(bottom: 30),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 12, 0),
              child: Row(
                children: [
                  const Expanded(
                    child: Text('Equalizer',
                        style:
                            TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
                  ),
                  Switch(
                    value: p.eqOn,
                    onChanged: (v) {
                      p.update(() => p.eqOn = v);
                      applyEqualizer();
                    },
                  ),
                ],
              ),
            ),
            SizedBox(
              height: 46,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                itemCount: kEqPresets.length,
                separatorBuilder: (_, __) => const SizedBox(width: 8),
                itemBuilder: (_, i) {
                  final name = kEqPresets.keys.elementAt(i);
                  return ChoiceChip(
                    label: Text(name),
                    selected: p.eqPreset == name,
                    onSelected: (_) {
                      p.update(() {
                        p.eqPreset = name;
                        p.eqGains = List<double>.from(kEqPresets[name]!);
                        p.eqOn = true;
                      });
                      applyEqualizer();
                    },
                  );
                },
              ),
            ),
            const SizedBox(height: 10),
            AnimatedOpacity(
              opacity: p.eqOn ? 1 : 0.45,
              duration: const Duration(milliseconds: 200),
              child: SizedBox(
                height: 250,
                child: Row(
                  children: [
                    for (var i = 0; i < kEqFreqs.length; i++)
                      Expanded(
                        child: Column(
                          children: [
                            Text(
                                '${p.eqGains[i] > 0 ? '+' : ''}${p.eqGains[i].toStringAsFixed(0)}',
                                style: TextStyle(
                                    fontSize: 10,
                                    color: Colors.white.withAlpha(150))),
                            Expanded(
                              child: RotatedBox(
                                quarterTurns: 3,
                                child: SliderTheme(
                                  data: SliderTheme.of(context).copyWith(
                                    trackHeight: 3,
                                    thumbShape: const RoundSliderThumbShape(
                                        enabledThumbRadius: 7, elevation: 0),
                                    overlayShape:
                                        const RoundSliderOverlayShape(
                                            overlayRadius: 14),
                                  ),
                                  child: Slider(
                                    min: -12,
                                    max: 12,
                                    value: p.eqGains[i],
                                    onChanged: (v) {
                                      p.update(() {
                                        p.eqGains[i] = v.roundToDouble();
                                        p.eqPreset = 'Custom';
                                        p.eqOn = true;
                                      });
                                      applyEqualizerSoon();
                                    },
                                    onChangeEnd: (_) => applyEqualizer(),
                                  ),
                                ),
                              ),
                            ),
                            Text(_hz(kEqFreqs[i]),
                                style: TextStyle(
                                    fontSize: 10,
                                    color: Colors.white.withAlpha(150))),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
              child: Row(
                children: [
                  Text('Preamp',
                      style: TextStyle(color: Colors.white.withAlpha(180))),
                  Expanded(
                    child: Slider(
                      min: -12,
                      max: 12,
                      divisions: 24,
                      label: '${p.eqPre.toStringAsFixed(0)} dB',
                      value: p.eqPre,
                      onChanged: (v) {
                        p.update(() {
                          p.eqPre = v;
                          p.eqOn = true;
                        });
                        applyEqualizerSoon();
                      },
                      onChangeEnd: (_) => applyEqualizer(),
                    ),
                  ),
                  SizedBox(
                    width: 44,
                    child: Text('${p.eqPre.toStringAsFixed(0)} dB',
                        textAlign: TextAlign.end,
                        style: const TextStyle(fontSize: 12)),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: OutlinedButton.icon(
                onPressed: () {
                  p.update(() {
                    p.eqGains = List<double>.filled(10, 0.0);
                    p.eqPre = 0;
                    p.eqPreset = 'Flat';
                  });
                  applyEqualizer();
                },
                icon: const Icon(Icons.restart_alt_rounded),
                label: const Text('Reset equalizer'),
              ),
            ),
          ],
        );
      },
    );
  });
}

// ---------------------------------------------------------------------
//  Power
// ---------------------------------------------------------------------
Future<void> showPowerSheet(BuildContext context) {
  return _sheet(context, (scroll) {
    return ListenableBuilder(
      listenable: uiPrefs,
      builder: (context, _) {
        final p = uiPrefs;
        Widget card(PowerMode m, IconData icon, String text) {
          final on = p.power == m;
          return Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
            child: InkWell(
              borderRadius: BorderRadius.circular(16),
              onTap: () {
                p.update(() => p.power = m);
                viz.restartTimer();
              },
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(16),
                  color: on ? p.accent.withAlpha(34) : Colors.white.withAlpha(10),
                  border: Border.all(
                      color: on ? p.accent : Colors.white.withAlpha(20),
                      width: on ? 1.6 : 1),
                ),
                child: Row(
                  children: [
                    Icon(icon, color: on ? p.accent : Colors.white70),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(powerLabel(m),
                              style: const TextStyle(
                                  fontSize: 15, fontWeight: FontWeight.w700)),
                          const SizedBox(height: 2),
                          Text(text,
                              style: TextStyle(
                                  fontSize: 12,
                                  color: Colors.white.withAlpha(150))),
                        ],
                      ),
                    ),
                    if (on) Icon(Icons.check_circle_rounded, color: p.accent),
                  ],
                ),
              ),
            ),
          );
        }

        return ListView(
          controller: scroll,
          padding: const EdgeInsets.only(bottom: 30),
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text('Power',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
            ),
            card(PowerMode.balanced, Icons.balance_rounded,
                'Smooth curves, everything on. Good for most people.'),
            card(PowerMode.saver, Icons.battery_saver_rounded,
                'Curves under the timeline are hidden and the audio-mode curves run at a lower speed.'),
            card(PowerMode.performance, Icons.bolt_rounded,
                'Fastest curves, and the picture keeps decoding when the app is hidden.'),
            const SizedBox(height: 8),
            SwitchListTile(
              title: const Text('Stop the picture in the background'),
              subtitle: const Text(
                  'When you leave the app (not in the floating window) only the sound keeps playing. Saves battery.'),
              value: p.bgVideoOff,
              onChanged: (v) => p.update(() => p.bgVideoOff = v),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
              child: Text(
                'Tip: audio mode (headphones button) turns the picture off completely and uses the least power.',
                style: TextStyle(fontSize: 12, color: Colors.white.withAlpha(130)),
              ),
            ),
          ],
        );
      },
    );
  });
}

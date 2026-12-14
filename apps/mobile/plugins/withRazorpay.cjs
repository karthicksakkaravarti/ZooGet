const { AndroidConfig, withAndroidManifest, withPodfile, withProjectBuildGradle } = require('expo/config-plugins');

module.exports = function withRazorpay(config) {
  config = withProjectBuildGradle(config, (mod) => {
    const pins = '// ZooGet Razorpay SDK versions';
    if (!mod.modResults.contents.includes(pins)) {
      mod.modResults.contents += `

${pins}
allprojects {
    configurations.configureEach {
        resolutionStrategy.force 'com.razorpay:checkout:1.6.41', 'com.razorpay:standard-core:1.7.23'
    }
}
`;
    }
    return mod;
  });

  config = withPodfile(config, (mod) => {
    // CocoaPods publishes 1.5.9 with Core 1.0.9. The 1.5.10 Swift Package is a separate release channel.
    const pod = "  pod 'razorpay-pod', '1.5.9'";
    if (!mod.modResults.contents.includes(pod)) {
      const target = /^target ['"][^'"]+['"] do\s*$/m;
      if (!target.test(mod.modResults.contents)) throw new Error('The Expo Podfile is missing its application target');
      mod.modResults.contents = mod.modResults.contents.replace(target, `$&\n${pod}\n`);
    }
    return mod;
  });

  return withAndroidManifest(config, (mod) => {
    const enabled = process.env.EXPO_PUBLIC_ENABLE_STAGING_RAZORPAY_CHECKOUT === '1' &&
      process.env.EXPO_PUBLIC_SUPABASE_URL?.trim().replace(/\/+$/, '') === 'https://ylmsejecbgavymaqscjt.supabase.co' &&
      /^sb_publishable_[A-Za-z0-9_-]+$/.test(process.env.EXPO_PUBLIC_SUPABASE_PUBLISHABLE_KEY?.trim() ?? '');
    const manifest = mod.modResults.manifest;
    manifest.$['xmlns:tools'] = 'http://schemas.android.com/tools';
    const app = AndroidConfig.Manifest.getMainApplicationOrThrow(mod.modResults);
    const deepLinkName = 'com.razorpay.DeeplinkActivity';
    app.activity ??= [];
    app.activity = app.activity.filter((activity) => activity.$['android:name'] !== deepLinkName);
    app.activity.push({ $: { 'android:name': deepLinkName, 'android:enabled': String(enabled) } });

    const providerName = 'androidx.startup.InitializationProvider';
    const razorpayInitializers = ['com.razorpay.RazorpayInitializer', 'com.razorpay.CoreInitializer'];
    app.provider ??= [];
    let provider = app.provider.find((entry) => entry.$['android:name'] === providerName);
    if (!provider) {
      provider = { $: { 'android:name': providerName, 'android:authorities': '${applicationId}.androidx-startup',
        'android:exported': 'false', 'tools:node': 'merge' } };
      app.provider.push(provider);
    }
    provider['meta-data'] ??= [];
    provider['meta-data'] = provider['meta-data'].filter((entry) => !razorpayInitializers.includes(entry.$['android:name']));
    provider['meta-data'].push(...razorpayInitializers.map((name) => ({ $: {
      'android:name': name, 'android:value': enabled ? 'androidx.startup' : 'disabled', 'tools:replace': 'android:value',
    } })));
    return mod;
  });
};

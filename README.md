# EffectCraft for iPhone (iOS)

نسخة الآيفون الأصلية من مشروع **[storytold/effectcraft](https://github.com/storytold/effectcraft)** — استوديو موشن جرافيكس ومؤثرات بصرية شبيه بـ After Effects مبني على **نفس محرك EffectCraft المكتوب بلغة Rust** مع تسريع **Apple Metal GPU (`wgpu`)** وواجهة **SwiftUI** مصممة بالكامل للمس على شاشة الآيفون.

> Native iPhone / iOS edition of **[storytold/effectcraft](https://github.com/storytold/effectcraft)** — powered by the real pure-Rust EffectCraft engine (`effectcraft-engine`, `effectcraft-gpu` on Apple Metal, `effectcraft-effects`, `effectcraft-media`, `effectcraft-export`) bridged via C-FFI to a touch-first SwiftUI interface.

---

## الميزات المدعومة (Features)

- **نفس المحرك الحقيقي لـ EffectCraft (Rust + Apple Metal):**
  - رندر فوري مسرّع عبر **Apple Metal** (`wgpu` compute shaders) مع انتقال تلقائي إلى CPU عند الحاجة.
  - **أكثر من 308 تأثير مدمج** (Blur & Sharpen, Color Correction, Distort, Generate, Stylize, Simulation, Keying, Time, Transitions...) مع محرر خصائص ديناميكي لكل تأثير.
  - **جميع أنواع الطبقات:** نصوص (مع دعم العربية **RTL**)، أشكال Vector Shapes، خلفيات Solid، صور وفيديوهات من ألبوم الآيفون أو تطبيق الملفات، Adjustment Layers، Null Objects، وكاميرات وإضاءة ثلاثية الأبعاد (3D Cameras & Lights).
  - **تايملاين تفاعلي باللمس + Keyframes + Graph Editor:** تحريك أي خاصية مع Easy Ease وEase In/Out ومعاينة المنحنيات.
  - **تعبيرات JavaScript (Expressions):** دعم `wiggle()`, `loopOut()`, وغيرها مباشرة داخل المحرك.
  - **تصدير فيديو بدون FFmpeg:** تصدير **H.264 MP4**, **HEVC (H.265)**, **AV1**, **Apple ProRes MOV**, **WebM VP9**, **Animated GIF**, **PNG**, و **Lottie JSON** مع حفظ مباشر لألبوم الصور أو المشاركة.
  - **توافق كامل مع ملفات المشاريع:** حفظ وفتح `.ecproj`، واستيراد `.lottie` و `.aep` (After Effects).

---

## هيكل المشروع (Architecture)

```text
effectcraft-ios/
├── rust/                              # جسر Rust C-FFI (libeffectcraft_ios.a)
│   ├── Cargo.toml                     # يربط محرك storytold/effectcraft الأصلي
│   ├── include/effectcraft_ios.h      # واجهة C-FFI
│   ├── include/module.modulemap       # تعريف Clang Module للاستيراد المباشر في Swift
│   └── src/
│       ├── bridge.rs                  # إدارة الجلسة، Metal GPU، الكاش، والتصدير
│       ├── lib.rs                     # دوال C-FFI الآمنة ضد الـ Panic
│       └── tests.rs                   # اختبارات تكاملية للرندر والتأثيرات وتصدير MP4/Lottie
├── ios/                               # تطبيق iPhone الأصلي بـ SwiftUI
│   ├── project.yml                    # ملف XcodeGen لتوليد EffectCraft.xcodeproj
│   └── EffectCraft/
│       ├── App/                       # نقطة الدخول و Info.plist
│       ├── Bridge/                    # EffectCraftEngine.swift (ربط Swift ↔ Rust FFI)
│       ├── Models/                    # نماذج Codable للطبقات والتأثيرات والمشاريع
│       └── Views/                     # StudioView, Viewport, Timeline, Inspector, 308 Effects, Export, Graph Editor
├── scripts/build-ios-xcframework.sh   # سكربت بناء EffectCraftCore.xcframework على macOS
└── .github/workflows/build-ios-ipa.yml # بناء ملف EffectCraft-iOS.ipa تلقائياً عبر GitHub Actions
```

---

## تحميل وتثبيت ملف `.ipa` على الآيفون

### 1) عبر GitHub Actions (بدون جهاز Mac)
1. افتح تبويب **Actions** في هذا المستودع.
2. افتح آخر تشغيل ناجح لـ **Build EffectCraft iOS (.ipa)**.
3. من قسم **Artifacts** حمّل **`EffectCraft-iOS-IPA`** واستخرج ملف `EffectCraft-iOS.ipa`.
4. ثبّته على الآيفون باستخدام أي أداة توقيع/تثبيت مثل **AltStore** أو **SideStore** أو **Sideloadly** أو **TrollStore** (أو عبر Xcode).

### 2) البناء محلياً على جهاز Mac مع Xcode
المتطلبات: Xcode 16+، Rust 1.95+، و `xcodegen` (`brew install xcodegen`).

```bash
# 1. بناء محرك Rust كـ XCFramework (يدعم iPhone + Simulator)
./scripts/build-ios-xcframework.sh

# 2. توليد مشروع Xcode
cd ios && xcodegen generate

# 3. فتح المشروع في Xcode والتشغيل مباشرة على الآيفون
open EffectCraft.xcodeproj
```

---

## الترخيص (License)

مرخّص بنفس ترخيص [storytold/effectcraft](https://github.com/storytold/effectcraft): **MIT OR Apache-2.0**.

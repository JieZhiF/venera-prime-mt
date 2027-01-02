# AGP 9 / R8 full mode strips no-arg constructors on classes kept only by
# `-keep class * implements com.google.firebase.components.ComponentRegistrar`
# (shipped by firebase-components:16.1.0), which prevents MlKitContext from
# instantiating BarcodeRegistrar / CommonComponentRegistrar / VisionCommonRegistrar
# and triggers a NullPointerException in zzg.zzb(BarcodeScannerOptions) when
# opening the WebDAV QR scanner in release builds.
-keep class * implements com.google.firebase.components.ComponentRegistrar {
    <init>();
    public java.util.List getComponents();
}

# mobile_scanner:7.2.0 ships `-keep class com.google.mlkit.* { *; }` (single
# wildcard), which misses nested packages such as com.google.mlkit.vision.*.
-keep class com.google.mlkit.** { *; }

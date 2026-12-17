# The voice engine's native code looks these classes and their fields up by name. Renaming them crashes the app.
-keep class com.k2fsa.sherpa.onnx.** { *; }

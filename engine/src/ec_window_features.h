#ifndef ENGINE_CORE_EC_WINDOW_FEATURES_H_
#define ENGINE_CORE_EC_WINDOW_FEATURES_H_

// Has Chrome make its browsers' windows EngineBrowserWindows (patches/0021)
// with EngineCore's own per-window features (patches/0022). Call it before
// any browser exists.
void SetUpBrowserWindows();

// Makes an ECWindow for each window Chrome opens for a page from now on.
// Call it once browser startup has finished.
void ObserveChromeOpenedWindows();

#endif  // ENGINE_CORE_EC_WINDOW_FEATURES_H_

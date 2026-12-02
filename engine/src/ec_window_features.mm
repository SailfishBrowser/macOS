#import "engine_core/ec_window_features.h"

#include <memory>
#include <optional>

#include "base/functional/bind.h"
#include "base/no_destructor.h"
#include "base/scoped_observation.h"
#include "chrome/browser/ui/browser_window/public/browser_collection_observer.h"
#include "chrome/browser/ui/browser_window/public/browser_window_interface.h"
#include "chrome/browser/ui/browser_window/public/embedder_browser_window_features.h"
#include "chrome/browser/ui/browser_window/public/global_browser_collection.h"
#include "chrome/browser/ui/side_panel/side_panel_ui.h"
#import "engine_core/ec_browser_context_private.h"
#import "engine_core/ec_browser_window.h"
#import "engine_core/ec_web_contents_private.h"
#include "ui/base/unowned_user_data/scoped_unowned_user_data.h"

namespace {

// The SidePanelUI of a window that has no side panel: nothing is ever showing
// and requests to show one open nothing, as the README's "side panel actions
// do nothing". Per-tab features such as reading mode look it up.
class EngineSidePanelUI : public SidePanelUI {
 public:
  explicit EngineSidePanelUI(BrowserWindowInterface* browser)
      : scoped_unowned_user_data_(browser->GetUnownedUserDataHost(), *this) {}

  void Show(SidePanelEntryId entry_id,
            std::optional<SidePanelOpenTrigger> open_trigger,
            bool suppress_animations) override {}
  void Show(SidePanelEntryKey entry_key,
            std::optional<SidePanelOpenTrigger> open_trigger,
            bool suppress_animations) override {}
  void ShowFrom(SidePanelEntryKey entry_key,
                gfx::Rect starting_bounds_in_browser_coordinates) override {}
  void Close(SidePanelEntryHideReason hide_reason,
             bool suppress_animations) override {}
  void Toggle(SidePanelEntryKey key,
              SidePanelOpenTrigger open_trigger) override {}
  std::optional<SidePanelEntryId> GetCurrentEntryId() const override {
    return std::nullopt;
  }
  int GetCurrentEntryDefaultContentWidth() const override { return 0; }
  void OverrideContentsWidth(int width) override {}
  void ResetContentsWidthOverride() override {}
  bool IsSidePanelShowing() const override { return false; }
  bool IsSidePanelEntryShowing(
      const SidePanelEntryKey& entry_key) const override {
    return false;
  }
  bool IsSidePanelEntryShowing(const SidePanelEntryKey& entry_key,
                               bool for_tab) const override {
    return false;
  }
  base::CallbackListSubscription RegisterSidePanelShown(
      ShownCallback callback) override {
    return shown_.Add(std::move(callback));
  }
  void OnActiveTabChanged(content::WebContents* old_contents,
                          content::WebContents* new_contents,
                          bool tab_removed_for_deletion) override {}
  content::WebContents* GetWebContentsForTest(SidePanelEntryId id) override {
    return nullptr;
  }
  void DisableAnimationsForTesting() override {}
  void SetNoDelaysForTesting(bool no_delays_for_testing) override {}

 private:
  base::RepeatingClosureList shown_;
  ui::ScopedUnownedUserData<SidePanelUI> scoped_unowned_user_data_;
};

// EngineCore's own features of each of its windows.
class EngineWindowFeatures : public EmbedderBrowserWindowFeatures::Feature {
 public:
  explicit EngineWindowFeatures(BrowserWindowInterface* browser)
      : side_panel_ui_(browser) {}

 private:
  EngineSidePanelUI side_panel_ui_;
};

std::unique_ptr<EmbedderBrowserWindowFeatures::Feature> CreateFeatures(
    BrowserWindowInterface* browser) {
  if (!EngineBrowserWindow::From(browser)) {
    return nullptr;
  }
  return std::make_unique<EngineWindowFeatures>(browser);
}

// Makes an ECWindow for each window Chrome opens for a page (a popup, a link
// to a new window) and tells its context, before Chrome puts the page in it.
class ChromeOpenedWindows : public BrowserCollectionObserver {
 public:
  ChromeOpenedWindows() {
    observation_.Observe(GlobalBrowserCollection::GetInstance());
  }

  void OnBrowserCreated(BrowserWindowInterface* browser) override {
    EngineBrowserWindow* window = EngineBrowserWindow::From(browser);
    if (!window || !window->chrome_opened()) {
      return;
    }
    ECBrowserContext* context =
        [ECBrowserContext contextForProfile:browser->GetProfile()];
    [context adoptChromeOpenedBrowser:browser];
  }

 private:
  base::ScopedObservation<GlobalBrowserCollection, BrowserCollectionObserver>
      observation_{this};
};

}  // namespace

void SetUpBrowserWindows() {
  BrowserWindow::SetEmbedderFactory(
      base::BindRepeating(&EngineBrowserWindow::Create));
  EmbedderBrowserWindowFeatures::SetFactory(
      base::BindRepeating(&CreateFeatures));
}

void ObserveChromeOpenedWindows() {
  static base::NoDestructor<ChromeOpenedWindows> windows;
}

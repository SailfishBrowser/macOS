#import "engine_core/ec_browser_window.h"

#include <set>

#include "base/functional/bind.h"
#include "base/no_destructor.h"
#include "base/task/sequenced_task_runner.h"
#include "chrome/browser/lifetime/browser_shutdown.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/ui/autofill/autofill_bubble_base.h"
#include "chrome/browser/ui/autofill/save_address_bubble_controller.h"
#include "chrome/browser/ui/autofill/update_address_bubble_controller.h"
#include "chrome/browser/ui/browser_active_state_manager/browser_active_state_manager.h"
#include "chrome/browser/ui/browser_window/public/browser_window_features.h"
#include "chrome/browser/ui/browser_window/public/browser_window_interface.h"
#include "chrome/browser/ui/exclusive_access/exclusive_access_manager.h"
#include "chrome/browser/ui/exclusive_access/fullscreen_controller.h"
#include "chrome/browser/ui/find_bar/find_bar.h"
#include "chrome/browser/ui/location_bar/location_bar.h"
#include "chrome/browser/ui/tabs/tab_strip_model.h"
#include "chrome/browser/ui/unload_controller.h"
#include "chrome/browser/ui/views/bubble_anchor_util_views.h"
#include "components/find_in_page/find_notification_details.h"
#include "content/public/browser/keyboard_event_processing_result.h"
#include "content/public/browser/navigation_controller.h"
#include "content/public/browser/web_contents.h"
#import "engine_core/ec_web_contents_private.h"
#include "net/base/apple/url_conversions.h"
#include "ui/base/mojom/window_show_state.mojom.h"
#include "ui/color/color_provider_key.h"
#include "ui/color/color_provider_manager.h"
#include "ui/gfx/geometry/rect.h"
#include "ui/gfx/mac/coordinate_conversion.h"
#include "ui/gfx/range/range.h"

// A location bar with no omnibox. Browser::OnTabDeactivated() saves the
// leaving tab's state into it.
class EngineLocationBar : public LocationBar {
 public:
  EngineLocationBar() : LocationBar(/*command_updater=*/nullptr) {}
  ~EngineLocationBar() override = default;

  void FocusLocation(bool is_user_initiated,
                     bool clear_focus_if_failed) override {}
  void FocusSearch() override {}
  void UpdateFocusBehavior(bool toolbar_visible) override {}
  void UpdateContentSettingsIcons() override {}
  void SaveStateToContents(content::WebContents* contents) override {}
  void Revert() override {}
  OmniboxView* GetOmniboxView() override { return nullptr; }
  OmniboxPopupView* GetOmniboxPopupView() override { return nullptr; }
  OmniboxController* GetOmniboxController() override { return nullptr; }
  bool ShouldCloseOmniboxPopup(ui::MouseEvent* event) override {
    return false;
  }
  content::WebContents* GetWebContents() override { return nullptr; }
  LocationBarModel* GetLocationBarModel() override { return nullptr; }
  std::optional<bubble_anchor_util::AnchorConfiguration> GetChipAnchor()
      override {
    return std::nullopt;
  }
  ChipController* GetChipController() override { return nullptr; }
  void AnnounceAlert(const std::u16string& announcement) override {}
  void OnChanged() override {}
  void UpdateWithoutTabRestore() override {}
  ui::TrackedElement* GetAnchorOrNull() override { return nullptr; }
  BrowserWindowInterface* GetBrowser() override { return nullptr; }
  Profile* GetProfile() override { return nullptr; }
  bool IsInitialized() const override { return true; }
  bool IsVisible() const override { return false; }
  bool IsDrawn() const override { return false; }
  bool IsFullscreen() const override { return false; }
  bool IsEditingOrEmpty() const override { return false; }
  bool IsMouseHovered() const override { return false; }
  bool IsFocusWithin() const override { return false; }
  void InvalidateLayout() override {}
  gfx::Rect Bounds() const override { return gfx::Rect(); }
  gfx::Rect BoundsInScreen() const override { return gfx::Rect(); }
  gfx::Size MinimumSize() const override { return gfx::Size(); }
  gfx::Size PreferredSize() const override { return gfx::Size(); }
  void Update(content::WebContents* contents) override {}
  void ResetTabState(content::WebContents* contents) override {}
  bool HasSecurityStateChanged() override { return false; }
  LocationBarTesting* GetLocationBarForTesting() override { return nullptr; }
};

namespace {

// The find bar FindBarController makes for Chrome's find commands. The shell's
// find field drives FindTabHelper itself, so it shows nothing.
class EngineFindBar : public FindBar {
 public:
  FindBarController* GetFindBarController() const override {
    return controller_;
  }
  void SetFindBarController(FindBarController* controller) override {
    controller_ = controller;
  }
  void Show(bool animate, bool focus) override {}
  void Hide(bool animate) override {}
  void SetFocusAndSelection() override {}
  void ClearResults(
      const find_in_page::FindNotificationDetails& results) override {}
  void StopAnimation() override {}
  void MoveWindowIfNecessary() override {}
  void SetFindTextAndSelectedRange(const std::u16string& find_text,
                                   const gfx::Range& selected_range) override {
    text_ = find_text;
  }
  std::u16string_view GetFindText() const override { return text_; }
  gfx::Range GetSelectedRange() const override { return gfx::Range(); }
  bool IsMatchCase() const override { return false; }
  void SetMatchCase(bool match_case) override {}
  void UpdateUIForFindResult(const find_in_page::FindNotificationDetails& result,
                             const std::u16string& find_text) override {}
  void AudibleAlert() override {}
  bool IsFindBarVisible() const override { return false; }
  void RestoreSavedFocus() override {}
  bool HasGlobalFindPasteboard() const override { return false; }
  void UpdateFindBarForChangedWebContents() override {}
  bool CanPopulateFromSelectedText() override { return false; }
  const FindBarTesting* GetFindBarTesting() const override { return nullptr; }
  bool HasFocus() const override { return false; }
  void CloseOverlappingBubbles() override {}
  views::Widget* GetHostWidget() override { return nullptr; }

 private:
  raw_ptr<FindBarController> controller_ = nullptr;
  std::u16string text_;
};

// A bubble that is never shown, which its controller sees as closed.
class EngineAutofillBubble : public autofill::AutofillBubbleBase {
 public:
  void Hide() override {}
  bool IsMouseHovered() const override { return false; }
};

// Gives autofill's bubble controllers a bubble that shows nothing. The shell
// offers cards itself (patches/0015).
class EngineAutofillBubbleHandler : public autofill::AutofillBubbleHandler {
 public:
  autofill::AutofillBubbleBase* ShowSaveCreditCardBubble(
      content::WebContents* web_contents,
      autofill::SaveCardBubbleController* controller,
      bool is_user_gesture) override {
    return &bubble_;
  }
  autofill::AutofillBubbleBase* ShowIbanBubble(
      content::WebContents* web_contents,
      autofill::IbanBubbleController* controller,
      bool is_user_gesture,
      autofill::IbanBubbleType bubble_type) override {
    return &bubble_;
  }
  autofill::AutofillBubbleBase* ShowOfferNotificationBubble(
      content::WebContents* web_contents,
      autofill::OfferNotificationBubbleController* controller,
      bool is_user_gesture) override {
    return &bubble_;
  }
  autofill::AutofillBubbleBase* ShowSaveAutofillAiDataBubble(
      content::WebContents* web_contents,
      autofill::AutofillAiImportDataController* controller) override {
    return &bubble_;
  }
  autofill::AutofillBubbleBase* ShowAutofillAiLocalSaveNotification(
      content::WebContents* web_contents,
      autofill::AutofillAiImportDataController* controller) override {
    return &bubble_;
  }
  autofill::AutofillBubbleBase* ShowSaveAddressProfileBubble(
      content::WebContents* web_contents,
      std::unique_ptr<autofill::SaveAddressBubbleController> controller,
      bool is_user_gesture) override {
    return &bubble_;
  }
  autofill::AutofillBubbleBase* ShowAddressSignInPromo(
      content::WebContents* web_contents,
      const autofill::AutofillProfile& autofill_profile) override {
    return &bubble_;
  }
  autofill::AutofillBubbleBase* ShowUpdateAddressProfileBubble(
      content::WebContents* web_contents,
      std::unique_ptr<autofill::UpdateAddressBubbleController> controller,
      bool is_user_gesture) override {
    return &bubble_;
  }
  autofill::AutofillBubbleBase* ShowFilledCardInformationBubble(
      content::WebContents* web_contents,
      autofill::FilledCardInformationBubbleController* controller,
      bool is_user_gesture) override {
    return &bubble_;
  }
  autofill::AutofillBubbleBase* ShowVirtualCardEnrollBubble(
      content::WebContents* web_contents,
      autofill::VirtualCardEnrollBubbleController* controller,
      bool is_user_gesture) override {
    return &bubble_;
  }
  autofill::AutofillBubbleBase* ShowVirtualCardEnrollConfirmationBubble(
      content::WebContents* web_contents,
      autofill::VirtualCardEnrollBubbleController* controller) override {
    return &bubble_;
  }
  autofill::AutofillBubbleBase* ShowMandatoryReauthBubble(
      content::WebContents* web_contents,
      autofill::MandatoryReauthBubbleController* controller,
      bool is_user_gesture,
      autofill::MandatoryReauthBubbleType bubble_type) override {
    return &bubble_;
  }
  autofill::AutofillBubbleBase* ShowSaveCardConfirmationBubble(
      content::WebContents* web_contents,
      autofill::SaveCardBubbleController* controller) override {
    return &bubble_;
  }
  autofill::AutofillBubbleBase* ShowSaveIbanConfirmationBubble(
      content::WebContents* web_contents,
      autofill::IbanBubbleController* controller) override {
    return &bubble_;
  }
  autofill::AutofillBubbleBase* ShowOmniboxAutofillBubble(
      content::WebContents* web_contents,
      autofill::OmniboxAutofillBubbleController* controller) override {
    return &bubble_;
  }
  autofill::AutofillBubbleBase* ShowPaymentsChurnedUsersBubble(
      content::WebContents* web_contents,
      autofill::PaymentsChurnedUsersBubbleController* controller,
      bool is_user_gesture) override {
    return &bubble_;
  }
  autofill::AutofillBubbleBase* ShowPaymentsChurnedUsersConfirmationBubble(
      content::WebContents* web_contents,
      autofill::PaymentsChurnedUsersBubbleController* controller) override {
    return &bubble_;
  }
  autofill::AutofillBubbleBase* ShowWalletReminderNoticeBubble(
      content::WebContents* web_contents,
      autofill::WalletReminderNoticeBubbleController* controller,
      bool is_user_gesture) override {
    return &bubble_;
  }

 private:
  EngineAutofillBubble bubble_;
};

// The owner the next window is made for, set around CreateBrowserWindow().
struct PendingOwner {
  __weak ECWindow* owner = nil;
  bool hidden = false;
  bool visible_to_extensions = true;
  bool set = false;
};

PendingOwner& Pending() {
  static base::NoDestructor<PendingOwner> pending;
  return *pending;
}

std::set<BrowserWindow*>& Windows() {
  static base::NoDestructor<std::set<BrowserWindow*>> windows;
  return *windows;
}

ECWebContents* Tab(content::WebContents* contents) {
  return contents ? [ECWebContents fromContents:contents] : nil;
}

}  // namespace

EngineBrowserWindow::ScopedOwner::ScopedOwner(ECWindow* owner,
                                              bool hidden,
                                              bool visible_to_extensions) {
  Pending() = {owner, hidden, visible_to_extensions, true};
}

EngineBrowserWindow::ScopedOwner::~ScopedOwner() {
  Pending() = {};
}

// static
std::unique_ptr<BrowserWindow, BrowserWindowDeleter>
EngineBrowserWindow::Create(BrowserWindowInterface* browser,
                            bool user_gesture,
                            bool in_tab_dragging) {
  if (browser->GetType() == BrowserWindowInterface::TYPE_DEVTOOLS) {
    return nullptr;
  }
  PendingOwner pending = Pending();
  Pending() = {};
  return std::unique_ptr<BrowserWindow, BrowserWindowDeleter>(
      new EngineBrowserWindow(browser, pending.owner, pending.hidden,
                              pending.visible_to_extensions, !pending.set));
}

// static
EngineBrowserWindow* EngineBrowserWindow::From(
    BrowserWindowInterface* browser) {
  BrowserWindow* window = BrowserWindow::FromBrowser(browser);
  return Windows().contains(window) ? static_cast<EngineBrowserWindow*>(window)
                                    : nullptr;
}

EngineBrowserWindow::EngineBrowserWindow(BrowserWindowInterface* browser,
                                         ECWindow* owner,
                                         bool hidden,
                                         bool visible_to_extensions,
                                         bool chrome_opened)
    : browser_(browser),
      owner_(owner),
      hidden_(hidden),
      visible_to_extensions_(visible_to_extensions),
      chrome_opened_(chrome_opened),
      location_bar_(std::make_unique<EngineLocationBar>()),
      autofill_bubble_handler_(
          std::make_unique<EngineAutofillBubbleHandler>()) {
  Windows().insert(this);
}

// As Chrome's windows tear down the browser's window features first.
EngineBrowserWindow::~EngineBrowserWindow() {
  browser_->GetFeatures().TearDownPreBrowserWindowDestruction();
  Windows().erase(this);
}

void EngineBrowserWindow::DeleteBrowserWindow() {
  delete this;
}

NSWindow* EngineBrowserWindow::Window() const {
  return owner_.nativeWindow;
}

// Several spaces share one NSWindow and only the active one reports it, so a
// lookup by NSWindow finds the space on screen.
void EngineBrowserWindow::SetFocused(bool focused) {
  if (focused_ == focused) {
    return;
  }
  focused_ = focused;
  BrowserActiveStateManager* manager =
      BrowserActiveStateManager::From(browser_);
  focused ? manager->DidBecomeActive() : manager->DidBecomeInactive();
}

bool EngineBrowserWindow::IsActive() const {
  return focused_;
}

bool EngineBrowserWindow::IsMaximized() const {
  return Window().zoomed;
}

bool EngineBrowserWindow::IsMinimized() const {
  return Window().miniaturized;
}

bool EngineBrowserWindow::IsFullscreen() const {
  return fullscreen_;
}

gfx::NativeWindow EngineBrowserWindow::GetNativeWindow() const {
  return gfx::NativeWindow(Window());
}

gfx::Rect EngineBrowserWindow::GetRestoredBounds() const {
  return GetBounds();
}

ui::mojom::WindowShowState EngineBrowserWindow::GetRestoredState() const {
  return ui::mojom::WindowShowState::kNormal;
}

gfx::Rect EngineBrowserWindow::GetBounds() const {
  NSWindow* window = Window();
  return window ? gfx::ScreenRectFromNSRect(window.frame) : gfx::Rect();
}

// The shell shows, places and closes its windows; Chrome's requests to do so
// are left to it.
void EngineBrowserWindow::Show() {}

void EngineBrowserWindow::Hide() {}

bool EngineBrowserWindow::IsVisible() const {
  return Window().visible;
}

void EngineBrowserWindow::ShowInactive() {}

// Chrome asks the window to close when its tab strip empties and when it
// closes the browser itself (quitting, a profile's browsers closing). The
// browser is destroyed only for the latter, on a later task, as Chrome's
// windows close: the strip may be telling its observers. A shell window keeps
// its browser when its last Chromium tab leaves.
void EngineBrowserWindow::Close() {
  if (closing_) {
    return;
  }
  bool chrome_closing =
      browser_shutdown::IsTryingToQuit() ||
      UnloadController::From(browser_)->is_attempting_to_close_browser();
  __weak ECWindow* owner = owner_;
  base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
      FROM_HERE, base::BindOnce(^{
        [owner browserDidAskToClose:chrome_closing];
      }));
}

// The page asked to be shown (Chrome activated its tab first). The shell
// selects the tab and raises its window itself.
void EngineBrowserWindow::Activate() {
  [owner_ requestActivationOfActiveTab];
}

void EngineBrowserWindow::Deactivate() {}

void EngineBrowserWindow::Maximize() {}

void EngineBrowserWindow::Minimize() {}

void EngineBrowserWindow::Restore() {}

void EngineBrowserWindow::SetBounds(const gfx::Rect& bounds) {}

void EngineBrowserWindow::FlashFrame(bool flash) {
  if (flash) {
    [NSApp requestUserAttention:NSInformationalRequest];
  }
}

ui::ZOrderLevel EngineBrowserWindow::GetZOrderLevel() const {
  return ui::ZOrderLevel::kNormal;
}

void EngineBrowserWindow::SetZOrderLevel(ui::ZOrderLevel order) {}

// The hidden window is never a place for Chrome to put a tab.
bool EngineBrowserWindow::IsOnCurrentWorkspace() const {
  return !hidden_;
}

bool EngineBrowserWindow::IsVisibleOnScreen() const {
  return Window().visible;
}

void EngineBrowserWindow::SetTopControlsShownRatio(
    content::WebContents* web_contents,
    float ratio) {}

bool EngineBrowserWindow::DoBrowserControlsShrinkRendererSize(
    const content::WebContents* contents) const {
  return false;
}

ui::NativeTheme* EngineBrowserWindow::GetNativeTheme() {
  return nullptr;
}

const ui::ThemeProvider* EngineBrowserWindow::GetThemeProvider() const {
  return nullptr;
}

const ui::ColorProvider* EngineBrowserWindow::GetColorProvider() const {
  return ui::ColorProviderManager::Get().GetColorProviderFor(
      ui::ColorProviderKey());
}

int EngineBrowserWindow::GetTopControlsHeight() const {
  return 0;
}

void EngineBrowserWindow::SetTopControlsGestureScrollInProgress(
    bool in_progress) {}

std::vector<StatusBubble*> EngineBrowserWindow::GetStatusBubbles() {
  return {};
}

void EngineBrowserWindow::UpdateTitleBar() {}

void EngineBrowserWindow::UpdateLoadingAnimations(bool is_visible) {}

void EngineBrowserWindow::OnActiveTabChanged(content::WebContents* old_contents,
                                             content::WebContents* new_contents,
                                             int index,
                                             int reason) {}

void EngineBrowserWindow::OnTabDetached(content::WebContents* contents,
                                        bool was_active) {}

gfx::Size EngineBrowserWindow::GetContentsSize() const {
  return GetBounds().size();
}

void EngineBrowserWindow::SetContentsSize(const gfx::Size& size) {}

autofill::AutofillBubbleHandler*
EngineBrowserWindow::GetAutofillBubbleHandler() {
  return autofill_bubble_handler_.get();
}

LocationBar* EngineBrowserWindow::GetLocationBar() const {
  return location_bar_.get();
}

ui::AcceleratorProvider* EngineBrowserWindow::GetAcceleratorProvider() {
  return nullptr;
}

PinnedToolbarActions* EngineBrowserWindow::GetPinnedToolbarActions() {
  return nullptr;
}

void EngineBrowserWindow::SetFocusToLocationBar(bool is_user_initiated) {}

void EngineBrowserWindow::UpdateReloadStopState(bool is_loading, bool force) {}

void EngineBrowserWindow::UpdateToolbar(content::WebContents* contents) {}

bool EngineBrowserWindow::UpdateToolbarSecurityState() {
  return false;
}

void EngineBrowserWindow::UpdateCustomTabBarVisibility(bool visible,
                                                       bool animate) {}

void EngineBrowserWindow::ResetToolbarTabState(content::WebContents* contents) {
}

void EngineBrowserWindow::FocusToolbar() {}

void EngineBrowserWindow::ToolbarSizeChanged(bool is_animating) {}

void EngineBrowserWindow::TabDraggingStatusChanged(bool is_dragging) {}

void EngineBrowserWindow::LinkOpeningFromGesture(
    ui::mojom::WindowOpenDisposition disposition) {}

void EngineBrowserWindow::FocusAppMenu() {}

bool EngineBrowserWindow::IsTabStripEditable() const {
  return true;
}

void EngineBrowserWindow::DisableTabStripEditingForTesting() {}

bool EngineBrowserWindow::IsToolbarVisible() const {
  return false;
}

bool EngineBrowserWindow::IsToolbarShowing() const {
  return false;
}

bool EngineBrowserWindow::IsLocationBarVisible() const {
  return false;
}

void EngineBrowserWindow::ShowUpdateChromeDialog() {}

void EngineBrowserWindow::ShowIntentPickerBubble(
    std::vector<apps::IntentPickerAppInfo> app_info,
    bool show_stay_in_chrome,
    bool show_remember_selection,
    apps::IntentPickerBubbleType bubble_type,
    const std::optional<url::Origin>& initiating_origin,
    IntentPickerResponse callback) {}

void EngineBrowserWindow::ShowBookmarkBubble(const GURL& url,
                                             bool already_bookmarked) {}

ShowTranslateBubbleResult EngineBrowserWindow::ShowTranslateBubble(
    content::WebContents* contents,
    translate::TranslateStep step,
    const std::string& source_language,
    const std::string& target_language,
    translate::TranslateErrors error_type,
    bool is_user_gesture) {
  return ShowTranslateBubbleResult::kBrowserWindowNotValid;
}

DownloadBubbleUIController*
EngineBrowserWindow::GetDownloadBubbleUIController() {
  return nullptr;
}

// Closing goes ahead; the shell warns about downloads itself.
void EngineBrowserWindow::ConfirmBrowserCloseWithPendingDownloads(
    int download_count,
    DownloadCloseType dialog_type,
    base::OnceCallback<void(bool)> callback) {
  std::move(callback).Run(true);
}

void EngineBrowserWindow::ShowAppMenu() {}

void EngineBrowserWindow::PreHandleDragUpdate(const content::DropData& drop_data,
                                              const gfx::PointF& point) {}

void EngineBrowserWindow::PreHandleDragExit() {}

void EngineBrowserWindow::HandleDragEnded() {}

content::KeyboardEventProcessingResult
EngineBrowserWindow::PreHandleKeyboardEvent(
    const input::NativeWebKeyboardEvent& event) {
  ECWebContents* tab =
      Tab(browser_->GetTabStripModel()->GetActiveWebContents());
  return [tab reservesKeyEvent:event]
             ? content::KeyboardEventProcessingResult::HANDLED
             : content::KeyboardEventProcessingResult::NOT_HANDLED;
}

bool EngineBrowserWindow::HandleKeyboardEvent(
    const input::NativeWebKeyboardEvent& event) {
  return [ECWebContents performUnhandledKeyEvent:event];
}

bool EngineBrowserWindow::HandleContextMenu(
    content::RenderFrameHost& render_frame_host,
    const content::ContextMenuParams& params) {
  return [Tab(content::WebContents::FromRenderFrameHost(&render_frame_host))
      showContextMenuForFrame:render_frame_host
                       params:params];
}

void EngineBrowserWindow::UpdateTargetURL(content::WebContents* contents,
                                          const GURL& url) {
  [Tab(contents) updateTargetURL:url];
}

// As content's default: the reload is not made.
bool EngineBrowserWindow::HandleRepostFormWarning(
    content::WebContents* contents) {
  contents->GetController().CancelPendingReload();
  return true;
}

// As content's default: nothing shows, and the page may recover.
bool EngineBrowserWindow::HandleRendererUnresponsive(
    content::WebContents* contents) {
  return true;
}

bool EngineBrowserWindow::OpenURLFromTab(content::WebContents* source,
                                         const content::OpenURLParams& params) {
  return [Tab(source) openURL:params];
}

void EngineBrowserWindow::WebContentsCreated(
    content::WebContents* source,
    content::WebContents* new_contents) {
  [Tab(source) didCreateContents:new_contents];
}

// Extensions never see a context's hidden window, nor a window the shell
// keeps from them.
bool EngineBrowserWindow::IsVisibleToExtensions() const {
  return visible_to_extensions_;
}

std::unique_ptr<FindBar> EngineBrowserWindow::CreateFindBar() {
  return std::make_unique<EngineFindBar>();
}

// No host, so Chrome's web-modal dialogs do not show (patches/0010, 0016 and
// 0020 read it).
web_modal::WebContentsModalDialogHost*
EngineBrowserWindow::GetWebContentsModalDialogHost() {
  return nullptr;
}

web_modal::WebContentsModalDialogHost*
EngineBrowserWindow::GetWebContentsModalDialogHostFor(
    content::WebContents* web_contents) {
  return nullptr;
}

void EngineBrowserWindow::ShowAvatarBubbleFromAvatarButton(
    bool is_source_accelerator) {}

void EngineBrowserWindow::ShowHatsDialog(
    const std::string& site_id,
    const std::optional<std::string>& hats_histogram_name,
    const std::optional<uint64_t> hats_survey_ukm_id,
    base::OnceClosure success_callback,
    base::OnceClosure failure_callback,
    const SurveyBitsData& product_specific_bits_data,
    const SurveyStringData& product_specific_string_data) {
  std::move(failure_callback).Run();
}

ExclusiveAccessContext* EngineBrowserWindow::GetExclusiveAccessContext() {
  return this;
}

std::string EngineBrowserWindow::GetWorkspace() const {
  return std::string();
}

bool EngineBrowserWindow::IsVisibleOnAllWorkspaces() const {
  return false;
}

void EngineBrowserWindow::ShowEmojiPanel() {}

std::unique_ptr<content::EyeDropper> EngineBrowserWindow::OpenEyeDropper(
    content::RenderFrameHost* frame,
    content::EyeDropperListener* listener) {
  return nullptr;
}

void EngineBrowserWindow::ShowCaretBrowsingDialog() {}

void EngineBrowserWindow::CreateTabSearchBubble() {}

void EngineBrowserWindow::CloseTabSearchBubble() {}

void EngineBrowserWindow::ShowIncognitoClearBrowsingDataDialog() {}

void EngineBrowserWindow::ShowIncognitoHistoryDisclaimerDialog() {}

bool EngineBrowserWindow::IsUnframedModeEnabled() const {
  return false;
}

bool EngineBrowserWindow::GetCanResize() {
  return true;
}

ui::mojom::WindowShowState EngineBrowserWindow::GetWindowShowState() const {
  return ui::mojom::WindowShowState::kNormal;
}

void EngineBrowserWindow::ShowChromeLabs() {}

BrowserView* EngineBrowserWindow::AsBrowserView() {
  return nullptr;
}

Profile* EngineBrowserWindow::GetProfile() {
  return browser_->GetProfile();
}

// Element full screen of the active tab. The page lays itself out as filling
// its view and the shell fills the screen with the view, which it reports once
// the request returns; FullscreenController then hears the transition ended.
void EngineBrowserWindow::EnterFullscreen(
    const url::Origin& origin,
    ExclusiveAccessBubbleType bubble_type,
    FullscreenTabParams fullscreen_tab_params) {
  fullscreen_ = true;
  content::WebContents* contents = GetWebContentsForExclusiveAccess();
  fullscreen_contents_ = contents->GetWeakPtr();
  __weak ECWebContents* tab = Tab(contents);
  NSURL* origin_url =
      origin.opaque() ? nil : net::NSURLWithGURL(origin.GetURL());
  base::WeakPtr<EngineBrowserWindow> weak = weak_factory_.GetWeakPtr();
  base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
      FROM_HERE, base::BindOnce(^{
        if (weak) {
          weak->FullscreenChanged();
        }
        [tab didEnterFullscreenForOrigin:origin_url];
      }));
}

void EngineBrowserWindow::ExitFullscreen() {
  fullscreen_ = false;
  __weak ECWebContents* tab = Tab(fullscreen_contents_.get());
  fullscreen_contents_.reset();
  base::WeakPtr<EngineBrowserWindow> weak = weak_factory_.GetWeakPtr();
  base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
      FROM_HERE, base::BindOnce(^{
        if (weak) {
          weak->FullscreenChanged();
        }
        [tab didExitFullscreen];
      }));
}

void EngineBrowserWindow::FullscreenChanged() {
  ExclusiveAccessManager::From(browser_)
      ->fullscreen_controller()
      ->WindowFullscreenStateChanged();
}

// No exit bubble shows.
void EngineBrowserWindow::UpdateExclusiveAccessBubble(
    const ExclusiveAccessBubbleParams& params,
    ExclusiveAccessBubbleHideCallback first_hide_callback) {
  if (first_hide_callback) {
    std::move(first_hide_callback)
        .Run(ExclusiveAccessBubbleHideReason::kNotShown);
  }
}

bool EngineBrowserWindow::IsExclusiveAccessBubbleDisplayed() const {
  return false;
}

void EngineBrowserWindow::OnExclusiveAccessUserInput() {}

// The active tab, when its delegate takes element full screen; otherwise
// FullscreenController refuses the page's request.
content::WebContents* EngineBrowserWindow::GetWebContentsForExclusiveAccess() {
  content::WebContents* contents =
      browser_->GetTabStripModel()->GetActiveWebContents();
  return [Tab(contents) takesFullscreen] ? contents : nullptr;
}

bool EngineBrowserWindow::CanUserEnterFullscreen() const {
  return false;
}

bool EngineBrowserWindow::CanUserExitFullscreen() const {
  return true;
}

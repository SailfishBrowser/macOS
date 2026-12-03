#ifndef ENGINE_CORE_EC_BROWSER_WINDOW_H_
#define ENGINE_CORE_EC_BROWSER_WINDOW_H_

#import <AppKit/AppKit.h>

#include <memory>
#include <string>
#include <vector>

#include "base/memory/raw_ptr.h"
#include "base/memory/weak_ptr.h"
#include "chrome/browser/ui/autofill/autofill_bubble_handler.h"
#include "chrome/browser/ui/browser_window.h"
#include "chrome/browser/ui/exclusive_access/exclusive_access_context.h"

@class ECWindow;
class EngineLocationBar;

// The BrowserWindow of every Browser EngineCore shows (a space, a Little
// Sailfish window, a window Chrome opens for a page) and of each context's
// hidden Browser. It has no Views and shows no Chrome UI: its geometry is the
// NSWindow showing its active tab, its keys, context menu, hovered link and
// element full screen go to the tab's ECWebContents, and every method that
// would show Chrome UI does nothing.
class EngineBrowserWindow : public BrowserWindow,
                            public ExclusiveAccessContext {
 public:
  // Binds the window the next CreateBrowserWindow() makes to `owner`, which is
  // a context's hidden window when `hidden`. Extensions see it when
  // `visible_to_extensions`.
  class ScopedOwner {
   public:
    ScopedOwner(ECWindow* owner, bool hidden, bool visible_to_extensions);
    ~ScopedOwner();
  };

  // The factory patches/0021 asks: a window for every type of browser but
  // DevTools, which keeps Chrome's.
  static std::unique_ptr<BrowserWindow, BrowserWindowDeleter> Create(
      BrowserWindowInterface* browser,
      bool user_gesture,
      bool in_tab_dragging);
  // Null for a browser whose window is not EngineCore's.
  static EngineBrowserWindow* From(BrowserWindowInterface* browser);

  EngineBrowserWindow(const EngineBrowserWindow&) = delete;
  EngineBrowserWindow& operator=(const EngineBrowserWindow&) = delete;

  BrowserWindowInterface* browser() const { return browser_; }
  ECWindow* owner() const { return owner_; }
  void set_owner(ECWindow* owner) { owner_ = owner; }
  bool hidden() const { return hidden_; }
  // A window Chrome opened, which no ECWindow had asked for.
  bool chrome_opened() const { return chrome_opened_; }
  // The shell's window became or stopped being key.
  void SetFocused(bool focused);
  // Close() does nothing once the bridge is closing the window itself.
  void set_closing() { closing_ = true; }

  // ui::BaseWindow:
  bool IsActive() const override;
  bool IsMaximized() const override;
  bool IsMinimized() const override;
  bool IsFullscreen() const override;
  gfx::NativeWindow GetNativeWindow() const override;
  gfx::Rect GetRestoredBounds() const override;
  ui::mojom::WindowShowState GetRestoredState() const override;
  gfx::Rect GetBounds() const override;
  void Show() override;
  void Hide() override;
  bool IsVisible() const override;
  void ShowInactive() override;
  void Close() override;
  void Activate() override;
  void Deactivate() override;
  void Maximize() override;
  void Minimize() override;
  void Restore() override;
  void SetBounds(const gfx::Rect& bounds) override;
  void FlashFrame(bool flash) override;
  ui::ZOrderLevel GetZOrderLevel() const override;
  void SetZOrderLevel(ui::ZOrderLevel order) override;

  // BrowserWindow:
  bool IsOnCurrentWorkspace() const override;
  bool IsVisibleOnScreen() const override;
  void SetTopControlsShownRatio(content::WebContents* web_contents,
                                float ratio) override;
  bool DoBrowserControlsShrinkRendererSize(
      const content::WebContents* contents) const override;
  ui::NativeTheme* GetNativeTheme() override;
  const ui::ThemeProvider* GetThemeProvider() const override;
  const ui::ColorProvider* GetColorProvider() const override;
  int GetTopControlsHeight() const override;
  void SetTopControlsGestureScrollInProgress(bool in_progress) override;
  std::vector<StatusBubble*> GetStatusBubbles() override;
  void UpdateTitleBar() override;
  void UpdateLoadingAnimations(bool is_visible) override;
  void OnActiveTabChanged(content::WebContents* old_contents,
                          content::WebContents* new_contents,
                          int index,
                          int reason) override;
  void OnTabDetached(content::WebContents* contents, bool was_active) override;
  gfx::Size GetContentsSize() const override;
  void SetContentsSize(const gfx::Size& size) override;
  autofill::AutofillBubbleHandler* GetAutofillBubbleHandler() override;
  LocationBar* GetLocationBar() const override;
  ui::AcceleratorProvider* GetAcceleratorProvider() override;
  PinnedToolbarActions* GetPinnedToolbarActions() override;
  void SetFocusToLocationBar(bool is_user_initiated) override;
  void UpdateReloadStopState(bool is_loading, bool force) override;
  void UpdateToolbar(content::WebContents* contents) override;
  bool UpdateToolbarSecurityState() override;
  void UpdateCustomTabBarVisibility(bool visible, bool animate) override;
  void ResetToolbarTabState(content::WebContents* contents) override;
  void FocusToolbar() override;
  void ToolbarSizeChanged(bool is_animating) override;
  void TabDraggingStatusChanged(bool is_dragging) override;
  void LinkOpeningFromGesture(
      ui::mojom::WindowOpenDisposition disposition) override;
  void FocusAppMenu() override;
  bool IsTabStripEditable() const override;
  void DisableTabStripEditingForTesting() override;
  bool IsToolbarVisible() const override;
  bool IsToolbarShowing() const override;
  bool IsLocationBarVisible() const override;
  void ShowUpdateChromeDialog() override;
  void ShowIntentPickerBubble(
      std::vector<apps::IntentPickerAppInfo> app_info,
      bool show_stay_in_chrome,
      bool show_remember_selection,
      apps::IntentPickerBubbleType bubble_type,
      const std::optional<url::Origin>& initiating_origin,
      IntentPickerResponse callback) override;
  void ShowBookmarkBubble(const GURL& url, bool already_bookmarked) override;
  ShowTranslateBubbleResult ShowTranslateBubble(
      content::WebContents* contents,
      translate::TranslateStep step,
      const std::string& source_language,
      const std::string& target_language,
      translate::TranslateErrors error_type,
      bool is_user_gesture) override;
  DownloadBubbleUIController* GetDownloadBubbleUIController() override;
  void ConfirmBrowserCloseWithPendingDownloads(
      int download_count,
      DownloadCloseType dialog_type,
      base::OnceCallback<void(bool)> callback) override;
  void ShowAppMenu() override;
  void PreHandleDragUpdate(const content::DropData& drop_data,
                           const gfx::PointF& point) override;
  void PreHandleDragExit() override;
  void HandleDragEnded() override;
  content::KeyboardEventProcessingResult PreHandleKeyboardEvent(
      const input::NativeWebKeyboardEvent& event) override;
  bool HandleKeyboardEvent(const input::NativeWebKeyboardEvent& event) override;
  bool HandleContextMenu(content::RenderFrameHost& render_frame_host,
                         const content::ContextMenuParams& params) override;
  void UpdateTargetURL(content::WebContents* contents,
                       const GURL& url) override;
  bool HandleRepostFormWarning(content::WebContents* contents) override;
  bool HandleRendererUnresponsive(content::WebContents* contents) override;
  bool OpenURLFromTab(content::WebContents* source,
                      const content::OpenURLParams& params) override;
  void WebContentsCreated(content::WebContents* source,
                          content::WebContents* new_contents) override;
  bool IsVisibleToExtensions() const override;
  std::unique_ptr<FindBar> CreateFindBar() override;
  web_modal::WebContentsModalDialogHost* GetWebContentsModalDialogHost()
      override;
  web_modal::WebContentsModalDialogHost* GetWebContentsModalDialogHostFor(
      content::WebContents* web_contents) override;
  void ShowAvatarBubbleFromAvatarButton(bool is_source_accelerator) override;
  void ShowHatsDialog(
      const std::string& site_id,
      const std::optional<std::string>& hats_histogram_name,
      const std::optional<uint64_t> hats_survey_ukm_id,
      base::OnceClosure success_callback,
      base::OnceClosure failure_callback,
      const SurveyBitsData& product_specific_bits_data,
      const SurveyStringData& product_specific_string_data) override;
  ExclusiveAccessContext* GetExclusiveAccessContext() override;
  std::string GetWorkspace() const override;
  bool IsVisibleOnAllWorkspaces() const override;
  void ShowEmojiPanel() override;
  std::unique_ptr<content::EyeDropper> OpenEyeDropper(
      content::RenderFrameHost* frame,
      content::EyeDropperListener* listener) override;
  void ShowCaretBrowsingDialog() override;
  void CreateTabSearchBubble() override;
  void CloseTabSearchBubble() override;
  void ShowIncognitoClearBrowsingDataDialog() override;
  void ShowIncognitoHistoryDisclaimerDialog() override;
  bool IsUnframedModeEnabled() const override;
  bool GetCanResize() override;
  ui::mojom::WindowShowState GetWindowShowState() const override;
  void ShowChromeLabs() override;
  BrowserView* AsBrowserView() override;

  // ExclusiveAccessContext:
  Profile* GetProfile() override;
  void EnterFullscreen(const url::Origin& origin,
                       ExclusiveAccessBubbleType bubble_type,
                       FullscreenTabParams fullscreen_tab_params) override;
  void ExitFullscreen() override;
  void UpdateExclusiveAccessBubble(
      const ExclusiveAccessBubbleParams& params,
      ExclusiveAccessBubbleHideCallback first_hide_callback) override;
  bool IsExclusiveAccessBubbleDisplayed() const override;
  void OnExclusiveAccessUserInput() override;
  content::WebContents* GetWebContentsForExclusiveAccess() override;
  bool CanUserEnterFullscreen() const override;
  bool CanUserExitFullscreen() const override;

 protected:
  void DeleteBrowserWindow() override;

 private:
  EngineBrowserWindow(BrowserWindowInterface* browser,
                      ECWindow* owner,
                      bool hidden,
                      bool visible_to_extensions,
                      bool chrome_opened);
  ~EngineBrowserWindow() override;

  NSWindow* Window() const;
  // Tells FullscreenController that the window entered or left full screen,
  // which the shell does as the call returns.
  void FullscreenChanged();

  const raw_ptr<BrowserWindowInterface> browser_;
  __weak ECWindow* owner_;
  const bool hidden_;
  const bool visible_to_extensions_;
  const bool chrome_opened_;
  bool focused_ = false;
  bool closing_ = false;
  // Element full screen, from EnterFullscreen() to ExitFullscreen().
  bool fullscreen_ = false;
  base::WeakPtr<content::WebContents> fullscreen_contents_;
  std::unique_ptr<EngineLocationBar> location_bar_;
  std::unique_ptr<autofill::AutofillBubbleHandler> autofill_bubble_handler_;
  base::WeakPtrFactory<EngineBrowserWindow> weak_factory_{this};
};

#endif  // ENGINE_CORE_EC_BROWSER_WINDOW_H_

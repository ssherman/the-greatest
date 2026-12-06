require "test_helper"

module Books
  class LayoutTest < ActionDispatch::IntegrationTest
    setup do
      host! "dev-new.thegreatestbooks.org"
    end

    # The nav links partial is rendered twice -- once in the desktop bar, once
    # in the drawer panel. A plain assert_select passes when one copy is
    # missing, which is exactly the edit this guards against.
    test "nav links render in both the desktop bar and the drawer panel" do
      get "/"

      assert_response :success
      assert_select ".navbar-center a[href=?]", "/authors", count: 1
      assert_select "#books-nav-drawer-panel a[href=?]", "/authors", count: 1
    end

    # Signed-in items live in the account menu so the centre links are the same
    # six for everyone; a centre that grew on sign-in is what overlapped the logo.
    test "the account menu holds My Books, Members and Logout; the centre holds neither" do
      get "/"

      assert_response :success
      assert_select ".navbar-end #navbar_my_books #books-account-menu a[href='/recommendations']", count: 1
      assert_select "#books-nav-drawer-panel #navbar_my_books a[href='/recommendations']", count: 1
      assert_select "#books-account-menu #navbar_members a[href='/members']", count: 1
      assert_select "#books-account-menu [data-auth-sign-out]", count: 1
      assert_select ".navbar-center #navbar_my_books", count: 0
      assert_select ".navbar-center #navbar_members", count: 0
    end

    test "the account button opens the menu popover and the login button opts in to hiding" do
      get "/"

      assert_select "#books-account-menu-button[popovertarget=?]", "books-account-menu"
      assert_select "#books-account-menu[popover]"
      assert_select "#navbar_login_button[data-signed-in-display=?]", "hidden"
    end

    test "the drawer panel is a sibling of the drawer content, not inside it" do
      get "/"

      assert_select "div.drawer > div.drawer-content"
      assert_select "div.drawer > div.drawer-side #books-nav-drawer-panel"
      assert_select "div.drawer-content #books-nav-drawer-panel", count: 0
    end

    test "the hamburger is a label pointing at the drawer toggle" do
      get "/"

      assert_select "#books-nav-drawer-button[for=?]", "books-nav-drawer"
      assert_select "input#books-nav-drawer[type=?]", "checkbox"
    end

    # The overlay label is the only way to close the drawer without JavaScript.
    test "the drawer has an overlay label that closes it" do
      get "/"

      assert_select ".drawer-side label.drawer-overlay[for=?]", "books-nav-drawer"
    end
  end
end

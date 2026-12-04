//
//  BackgroundCursor.swift
//  FreeDesk
//
// Original source: https://github.com/vinzdg/codenotch
// File Sources/Notch/BackgroundCursor.swift at commit 838bb4d625b7fb3d0331ba6e88fd358ad34a9ed0.
// The private-call declarations and the call are copied unmodified; the
// comments are FreeDesk's.
//
// MIT License
//
// Copyright (c) 2026 Vinz
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.

import AppKit

/// Lets FreeDesk set the cursor while another app is the active app.
///
/// The window server applies `NSCursor.set()` only from the active app.
/// FreeDesk's Dock, notch and panels do not activate FreeDesk, so without
/// this property the pointer stays an arrow over every control. The
/// connection property `SetsCursorInBackground` makes the window server
/// accept cursor changes from FreeDesk's connection. The two private
/// functions are looked up at run time: when a later macOS removes them,
/// `enable()` does nothing and FreeDesk still starts.
enum BackgroundCursor {
    private typealias DefaultConnection = @convention(c) () -> Int32
    private typealias SetProperty = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32

    private static var enabled = false

    static func enable() {
        guard !enabled else { return }
        enabled = true
        guard let handle = dlopen(nil, RTLD_NOW),
              let connection = dlsym(handle, "_CGSDefaultConnection"),
              let set = dlsym(handle, "CGSSetConnectionProperty")
        else { return }
        let cid = unsafeBitCast(connection, to: DefaultConnection.self)()
        _ = unsafeBitCast(set, to: SetProperty.self)(
            cid, cid, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
    }
}

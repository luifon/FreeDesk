// Private macOS API declarations used by FreeDesk.
//
// The declaration below is copied without change from AeroSpace
// (https://github.com/nikitabobko/AeroSpace, file
// Sources/PrivateApi/include/private.h, commit 0dd8d95d620e6e48eabd8d51da97e16ed41edce6).
// It is used under the MIT License of AeroSpace:
//
// MIT License
//
// Copyright (c) 2023 Nikita Bobko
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

#ifndef FREEDESK_PRIVATE_API_H
#define FREEDESK_PRIVATE_API_H

#import <ApplicationServices/ApplicationServices.h>

// Gives the window-server window id (CGWindowID) of an accessibility window.
AXError _AXUIElementGetWindow(AXUIElementRef element, uint32_t *identifier);

#endif

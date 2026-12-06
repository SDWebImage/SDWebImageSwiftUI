import XCTest
import SwiftUI
import ViewInspector
@testable import SDWebImageSwiftUI

class ImageManagerTests: XCTestCase {

    override func setUp() {
        super.setUp()
        // Put setup code here. This method is called before the invocation of each test method in the class.
    }

    override func tearDown() {
        // Put teardown code here. This method is called after the invocation of each test method in the class.
        super.tearDown()
    }
    
    func testImageManager() throws {
        let expectation = self.expectation(description: "ImageManager usage with Combine")
        let imageUrl = URL(string: "https://placehold.co/500x500.jpg")
        let imageManager = ImageManager()
        imageManager.setOnSuccess { image, cacheType, data in
            XCTAssertNotNil(image)
            expectation.fulfill()
        }
        imageManager.setOnFailure { error in
            XCTFail()
        }
        imageManager.setOnProgress { receivedSize, expectedSize in
            
        }
        imageManager.load(url: imageUrl)
        XCTAssertNotNil(imageManager.currentOperation)
        let sub = imageManager.objectWillChange
            .subscribe(on: RunLoop.main)
            .receive(on: RunLoop.main)
            .sink { value in
                print(value)
        }
        sub.cancel()
        self.waitForExpectations(timeout: 10, handler: nil)
    }

    func testImageManagerProgressDispatchesToMainThread() throws {
        let expectation = self.expectation(description: "ImageManager progress on main thread")
        let imageUrl = URL(string: "https://example.com/test.png")
        let imageManager = ImageManager()
        
        class MockLoader: NSObject, SDImageLoader {
            func canRequestImage(for url: URL?) -> Bool { true }
            func requestImage(with url: URL?, options: SDWebImageOptions = [], context: [SDWebImageContextOption : Any]?, progress: SDImageLoaderProgressBlock?, completed: SDImageLoaderCompletedBlock? = nil) -> SDWebImageOperation? {
                DispatchQueue.global(qos: .userInitiated).async {
                    progress?(50, 100, url)
                    DispatchQueue.global(qos: .userInitiated).async {
                        completed?(nil, nil, nil, true)
                    }
                }
                return nil
            }
            func shouldBlockFailedURL(with url: URL, error: Error) -> Bool { false }
        }
        
        let mockManager = SDWebImageManager(cache: SDImageCache.shared, loader: MockLoader())
        
        imageManager.setOnProgress { receivedSize, expectedSize in
            XCTAssertTrue(Thread.isMainThread)
            XCTAssertEqual(imageManager.indicatorStatus.progress, 0.5)
            XCTAssertEqual(receivedSize, 50)
            XCTAssertEqual(expectedSize, 100)
            expectation.fulfill()
        }
        
        imageManager.load(url: imageUrl, context: [.customManager: mockManager])
        self.waitForExpectations(timeout: 5, handler: nil)
    }

    func testImageManagerStaleProgressIgnoredOnCancellation() throws {
        let expectation = self.expectation(description: "Cancelled progress ignored")
        let imageUrl = URL(string: "https://example.com/cancelled.png")
        let imageManager = ImageManager()
        
        var progressHandler: SDImageLoaderProgressBlock?
        class MockDelayedLoader: NSObject, SDImageLoader {
            var onProgressSaved: ((SDImageLoaderProgressBlock?) -> Void)?
            func canRequestImage(for url: URL?) -> Bool { true }
            func requestImage(with url: URL?, options: SDWebImageOptions = [], context: [SDWebImageContextOption : Any]?, progress: SDImageLoaderProgressBlock?, completed: SDImageLoaderCompletedBlock? = nil) -> SDWebImageOperation? {
                onProgressSaved?(progress)
                return nil
            }
            func shouldBlockFailedURL(with url: URL, error: Error) -> Bool { false }
        }
        
        let loader = MockDelayedLoader()
        loader.onProgressSaved = { handler in
            progressHandler = handler
        }
        let mockManager = SDWebImageManager(cache: SDImageCache.shared, loader: loader)
        
        var progressCalled = false
        imageManager.setOnProgress { _, _ in
            progressCalled = true
        }
        
        imageManager.load(url: imageUrl, options: [.fromLoaderOnly], context: [.customManager: mockManager])
        guard let handler = progressHandler else {
            XCTFail("Progress handler was not captured")
            return
        }
        imageManager.cancel()
        XCTAssertEqual(imageManager.indicatorStatus.progress, 0)
        
        DispatchQueue.global(qos: .userInitiated).async {
            handler(50, 100, imageUrl)
            DispatchQueue.main.async {
                XCTAssertFalse(progressCalled)
                XCTAssertEqual(imageManager.indicatorStatus.progress, 0)
                expectation.fulfill()
            }
        }
        
        self.waitForExpectations(timeout: 5, handler: nil)
    }

    func testImageManagerCompletionSerializesAfterProgress() throws {
        let expectation = self.expectation(description: "Completion runs after progress and sets progress to 1")
        let imageUrl = URL(string: "https://example.com/progress_complete.png")
        let imageManager = ImageManager()
        
        class MockLoader: NSObject, SDImageLoader {
            func canRequestImage(for url: URL?) -> Bool { true }
            func requestImage(with url: URL?, options: SDWebImageOptions = [], context: [SDWebImageContextOption : Any]?, progress: SDImageLoaderProgressBlock?, completed: SDImageLoaderCompletedBlock? = nil) -> SDWebImageOperation? {
                DispatchQueue.global(qos: .userInitiated).async {
                    progress?(50, 100, url)
                    completed?(PlatformImage(), Data(), nil, true)
                }
                return nil
            }
            func shouldBlockFailedURL(with url: URL, error: Error) -> Bool { false }
        }
        
        let mockManager = SDWebImageManager(cache: SDImageCache.shared, loader: MockLoader())
        var progressValues: [Double] = []
        imageManager.setOnProgress { receivedSize, expectedSize in
            progressValues.append(imageManager.indicatorStatus.progress)
        }
        imageManager.setOnSuccess { image, data, cacheType in
            XCTAssertTrue(Thread.isMainThread)
            XCTAssertEqual(progressValues, [0.5])
            XCTAssertEqual(imageManager.indicatorStatus.progress, 1)
            XCTAssertFalse(imageManager.indicatorStatus.isLoading)
            // Wait an additional runloop turn to confirm no subsequent progress updates overwrite it
            DispatchQueue.main.async {
                XCTAssertEqual(imageManager.indicatorStatus.progress, 1)
                expectation.fulfill()
            }
        }
        
        imageManager.load(url: imageUrl, options: [.fromLoaderOnly], context: [.customManager: mockManager])
        self.waitForExpectations(timeout: 5, handler: nil)
    }

    func testImageManagerRefreshCachedDeliversBothCachedAndRefreshedImages() throws {
        let expectation = self.expectation(description: "RefreshCached delivers cached then refreshed image")
        let imageUrl = URL(string: "https://example.com/refresh.png")
        let imageManager = ImageManager()
        
        class MockRefreshLoader: NSObject, SDImageLoader {
            func canRequestImage(for url: URL?) -> Bool { true }
            func requestImage(with url: URL?, options: SDWebImageOptions = [], context: [SDWebImageContextOption : Any]?, progress: SDImageLoaderProgressBlock?, completed: SDImageLoaderCompletedBlock? = nil) -> SDWebImageOperation? {
                DispatchQueue.global(qos: .userInitiated).async {
                    progress?(50, 100, url)
                    completed?(PlatformImage(), Data(), nil, true)
                }
                return nil
            }
            func shouldBlockFailedURL(with url: URL, error: Error) -> Bool { false }
        }
        
        let cachedImage = PlatformImage()
        let cacheKey = SDWebImageManager.shared.cacheKey(for: imageUrl)
        SDImageCache.shared.store(cachedImage, forKey: cacheKey, toDisk: false)
        
        let mockManager = SDWebImageManager(cache: SDImageCache.shared, loader: MockRefreshLoader())
        var results: [(image: PlatformImage, cacheType: SDImageCacheType)] = []
        var refreshProgressObserved = false
        
        imageManager.setOnProgress { received, expected in
            if received == 50 && expected == 100 {
                refreshProgressObserved = true
            }
        }
        
        imageManager.setOnSuccess { image, data, cacheType in
            results.append((image, cacheType))
            if results.count == 2 {
                XCTAssertEqual(results[0].cacheType, .memory)
                XCTAssertTrue(refreshProgressObserved)
                XCTAssertFalse(imageManager.indicatorStatus.isLoading)
                XCTAssertEqual(imageManager.indicatorStatus.progress, 1)
                expectation.fulfill()
            }
        }
        
        imageManager.load(url: imageUrl, options: [.refreshCached], context: [.customManager: mockManager])
        self.waitForExpectations(timeout: 5, handler: nil)
    }

    func testImageManagerRefreshCachedWithCacheNotModifiedCompletesLoading() throws {
        let expectation = self.expectation(description: "RefreshCached with cache not modified completes loading")
        let imageUrl = URL(string: "https://example.com/refresh_not_modified.png")
        let imageManager = ImageManager()
        
        class MockNotModifiedLoader: NSObject, SDImageLoader {
            func canRequestImage(for url: URL?) -> Bool { true }
            func requestImage(with url: URL?, options: SDWebImageOptions = [], context: [SDWebImageContextOption : Any]?, progress: SDImageLoaderProgressBlock?, completed: SDImageLoaderCompletedBlock? = nil) -> SDWebImageOperation? {
                DispatchQueue.global(qos: .userInitiated).async {
                    let notModifiedError = NSError(domain: SDWebImageErrorDomain, code: SDWebImageError.cacheNotModified.rawValue, userInfo: nil)
                    completed?(nil, nil, notModifiedError, true)
                }
                return nil
            }
            func shouldBlockFailedURL(with url: URL, error: Error) -> Bool { false }
        }
        
        let cachedImage = PlatformImage()
        let cacheKey = SDWebImageManager.shared.cacheKey(for: imageUrl)
        SDImageCache.shared.store(cachedImage, forKey: cacheKey, toDisk: false)
        
        let mockManager = SDWebImageManager(cache: SDImageCache.shared, loader: MockNotModifiedLoader())
        var completionCallCount = 0
        
        imageManager.setOnSuccess { image, data, cacheType in
            completionCallCount += 1
            XCTAssertEqual(cacheType, .memory)
            XCTAssertFalse(imageManager.indicatorStatus.isLoading)
            XCTAssertEqual(imageManager.indicatorStatus.progress, 1)
        }
        
        imageManager.load(url: imageUrl, options: [.refreshCached], context: [.customManager: mockManager])
        
        // Wait and confirm that loading remains complete (not hanging in isLoading == true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            XCTAssertEqual(completionCallCount, 1)
            XCTAssertFalse(imageManager.indicatorStatus.isLoading)
            XCTAssertEqual(imageManager.indicatorStatus.progress, 1)
            expectation.fulfill()
        }
        self.waitForExpectations(timeout: 5, handler: nil)
    }

    func testImageManagerRefreshCachedWithFromCacheOnlyCompletesLoading() throws {
        let expectation = self.expectation(description: "RefreshCached with fromCacheOnly completes loading and drops late progress")
        let imageUrl = URL(string: "https://example.com/refresh_from_cache_only.png")
        let imageManager = ImageManager()
        
        var progressHandler: SDImageLoaderProgressBlock?
        class MockForbiddenLoader: NSObject, SDImageLoader {
            var onProgressSaved: ((SDImageLoaderProgressBlock?) -> Void)?
            func canRequestImage(for url: URL?) -> Bool { true }
            func requestImage(with url: URL?, options: SDWebImageOptions = [], context: [SDWebImageContextOption : Any]?, progress: SDImageLoaderProgressBlock?, completed: SDImageLoaderCompletedBlock? = nil) -> SDWebImageOperation? {
                onProgressSaved?(progress)
                return nil
            }
            func shouldBlockFailedURL(with url: URL, error: Error) -> Bool { false }
        }
        
        let loader = MockForbiddenLoader()
        loader.onProgressSaved = { handler in
            progressHandler = handler
        }
        
        let cachedImage = PlatformImage()
        let cacheKey = SDWebImageManager.shared.cacheKey(for: imageUrl)
        SDImageCache.shared.store(cachedImage, forKey: cacheKey, toDisk: false)
        
        let mockManager = SDWebImageManager(cache: SDImageCache.shared, loader: loader)
        var progressCallCount = 0
        imageManager.setOnProgress { _, _ in
            progressCallCount += 1
        }
        
        imageManager.setOnSuccess { image, data, cacheType in
            XCTAssertEqual(cacheType, .memory)
            XCTAssertFalse(imageManager.indicatorStatus.isLoading)
            XCTAssertEqual(imageManager.indicatorStatus.progress, 1)
            
            // Attempt to deliver late progress after completion
            progressHandler?(50, 100, imageUrl)
            DispatchQueue.main.async {
                XCTAssertEqual(progressCallCount, 0)
                XCTAssertEqual(imageManager.indicatorStatus.progress, 1)
                XCTAssertFalse(imageManager.indicatorStatus.isLoading)
                expectation.fulfill()
            }
        }
        
        imageManager.load(url: imageUrl, options: [.refreshCached, .fromCacheOnly], context: [.customManager: mockManager])
        self.waitForExpectations(timeout: 5, handler: nil)
    }

    func testImageManagerRefreshCachedProgressBeforeCacheNotModifiedKeepsProgressAtOne() throws {
        let expectation = self.expectation(description: "RefreshCached progress before cacheNotModified keeps progress at 1")
        let imageUrl = URL(string: "https://example.com/refresh_progress_not_modified.png")
        let imageManager = ImageManager()
        
        class MockProgressNotModifiedLoader: NSObject, SDImageLoader {
            func canRequestImage(for url: URL?) -> Bool { true }
            func requestImage(with url: URL?, options: SDWebImageOptions = [], context: [SDWebImageContextOption : Any]?, progress: SDImageLoaderProgressBlock?, completed: SDImageLoaderCompletedBlock? = nil) -> SDWebImageOperation? {
                DispatchQueue.global(qos: .userInitiated).async {
                    progress?(25, 100, url)
                    let notModifiedError = NSError(domain: SDWebImageErrorDomain, code: SDWebImageError.cacheNotModified.rawValue, userInfo: nil)
                    completed?(nil, nil, notModifiedError, true)
                }
                return nil
            }
            func shouldBlockFailedURL(with url: URL, error: Error) -> Bool { false }
        }
        
        let cachedImage = PlatformImage()
        let cacheKey = SDWebImageManager.shared.cacheKey(for: imageUrl)
        SDImageCache.shared.store(cachedImage, forKey: cacheKey, toDisk: false)
        
        let mockManager = SDWebImageManager(cache: SDImageCache.shared, loader: MockProgressNotModifiedLoader())
        var completionCount = 0
        imageManager.setOnSuccess { _, _, cacheType in
            completionCount += 1
            XCTAssertEqual(cacheType, .memory)
            XCTAssertFalse(imageManager.indicatorStatus.isLoading)
            XCTAssertEqual(imageManager.indicatorStatus.progress, 1)
        }
        
        imageManager.load(url: imageUrl, options: [.refreshCached], context: [.customManager: mockManager])
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            XCTAssertEqual(completionCount, 1)
            XCTAssertFalse(imageManager.indicatorStatus.isLoading)
            XCTAssertEqual(imageManager.indicatorStatus.progress, 1)
            expectation.fulfill()
        }
        self.waitForExpectations(timeout: 5, handler: nil)
    }

    func testImageManagerStartingNewLoadInSuccessBlockPreservesNewLoadToken() throws {
        let expectation = self.expectation(description: "Starting new load inside successBlock preserves new load token")
        let url1 = URL(string: "https://example.com/chained_1.png")
        let url2 = URL(string: "https://example.com/chained_2.png")
        let imageManager = ImageManager()
        
        class MockChainedLoader: NSObject, SDImageLoader {
            func canRequestImage(for url: URL?) -> Bool { true }
            func requestImage(with url: URL?, options: SDWebImageOptions = [], context: [SDWebImageContextOption : Any]?, progress: SDImageLoaderProgressBlock?, completed: SDImageLoaderCompletedBlock? = nil) -> SDWebImageOperation? {
                DispatchQueue.global(qos: .userInitiated).async {
                    if url?.lastPathComponent == "chained_2.png" {
                        progress?(50, 100, url)
                    }
                    completed?(PlatformImage(), Data(), nil, true)
                }
                return nil
            }
            func shouldBlockFailedURL(with url: URL, error: Error) -> Bool { false }
        }
        
        let mockManager = SDWebImageManager(cache: SDImageCache.shared, loader: MockChainedLoader())
        var progressObservedForSecondLoad = false
        var completions = 0
        
        imageManager.setOnProgress { received, expected in
            if received == 50 && expected == 100 {
                progressObservedForSecondLoad = true
            }
        }
        
        imageManager.setOnSuccess { _, _, _ in
            completions += 1
            if completions == 1 {
                imageManager.load(url: url2, options: [.fromLoaderOnly], context: [.customManager: mockManager])
            } else if completions == 2 {
                XCTAssertTrue(progressObservedForSecondLoad)
                XCTAssertFalse(imageManager.indicatorStatus.isLoading)
                XCTAssertEqual(imageManager.indicatorStatus.progress, 1)
                expectation.fulfill()
            }
        }
        
        imageManager.load(url: url1, options: [.fromLoaderOnly], context: [.customManager: mockManager])
        self.waitForExpectations(timeout: 5, handler: nil)
    }

    func testImageManagerLateProgressIgnoredAfterCompletion() throws {
        let expectation = self.expectation(description: "Late progress after completion is ignored")
        let imageUrl = URL(string: "https://example.com/late_progress.png")
        let imageManager = ImageManager()
        
        var progressHandler: SDImageLoaderProgressBlock?
        class MockLateLoader: NSObject, SDImageLoader {
            var onProgressSaved: ((SDImageLoaderProgressBlock?) -> Void)?
            func canRequestImage(for url: URL?) -> Bool { true }
            func requestImage(with url: URL?, options: SDWebImageOptions = [], context: [SDWebImageContextOption : Any]?, progress: SDImageLoaderProgressBlock?, completed: SDImageLoaderCompletedBlock? = nil) -> SDWebImageOperation? {
                onProgressSaved?(progress)
                DispatchQueue.global(qos: .userInitiated).async {
                    completed?(PlatformImage(), Data(), nil, true)
                }
                return nil
            }
            func shouldBlockFailedURL(with url: URL, error: Error) -> Bool { false }
        }
        
        let loader = MockLateLoader()
        loader.onProgressSaved = { handler in
            progressHandler = handler
        }
        let mockManager = SDWebImageManager(cache: SDImageCache.shared, loader: loader)
        
        var progressCallCount = 0
        imageManager.setOnProgress { _, _ in
            progressCallCount += 1
        }
        
        imageManager.setOnSuccess { image, data, cacheType in
            XCTAssertEqual(imageManager.indicatorStatus.progress, 1)
            XCTAssertFalse(imageManager.indicatorStatus.isLoading)
            
            // Deliver a late progress callback after completion has finished
            DispatchQueue.global(qos: .userInitiated).async {
                progressHandler?(50, 100, imageUrl)
                DispatchQueue.main.async {
                    XCTAssertEqual(progressCallCount, 0)
                    XCTAssertEqual(imageManager.indicatorStatus.progress, 1)
                    expectation.fulfill()
                }
            }
        }
        
        imageManager.load(url: imageUrl, options: [.fromLoaderOnly], context: [.customManager: mockManager])
        self.waitForExpectations(timeout: 5, handler: nil)
    }

    func testImageManagerCompletionRunsOnMainQueueWithCustomCallbackQueue() throws {
        let expectation = self.expectation(description: "Completion dispatches to main queue when custom callback queue is set")
        let imageUrl = URL(string: "https://example.com/custom_queue.png")
        let imageManager = ImageManager()
        
        class MockLoader: NSObject, SDImageLoader {
            func canRequestImage(for url: URL?) -> Bool { true }
            func requestImage(with url: URL?, options: SDWebImageOptions = [], context: [SDWebImageContextOption : Any]?, progress: SDImageLoaderProgressBlock?, completed: SDImageLoaderCompletedBlock? = nil) -> SDWebImageOperation? {
                DispatchQueue.global(qos: .userInitiated).async {
                    completed?(PlatformImage(), Data(), nil, true)
                }
                return nil
            }
            func shouldBlockFailedURL(with url: URL, error: Error) -> Bool { false }
        }
        
        let mockManager = SDWebImageManager(cache: SDImageCache.shared, loader: MockLoader())
        let callbackQueue = SDCallbackQueue.global
        
        imageManager.setOnSuccess { image, data, cacheType in
            XCTAssertTrue(Thread.isMainThread)
            XCTAssertEqual(imageManager.indicatorStatus.progress, 1)
            XCTAssertFalse(imageManager.indicatorStatus.isLoading)
            expectation.fulfill()
        }
        
        imageManager.load(url: imageUrl, options: [.fromLoaderOnly], context: [.customManager: mockManager, .callbackQueue: callbackQueue])
        self.waitForExpectations(timeout: 5, handler: nil)
    }
}

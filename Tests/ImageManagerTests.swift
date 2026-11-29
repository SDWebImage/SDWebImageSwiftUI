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
}

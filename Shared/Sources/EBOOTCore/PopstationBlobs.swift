//
//  PopstationBlobs.swift
//  EBOOT Studio
//
//  Template blobs used to build PSP EBOOT.PBP files for PSX Classics.
//  Extracted verbatim from pop-fe (Ronnie Sahlberg, LGPLv2.1):
//  https://github.com/sahlberg/pop-fe
//

import Foundation

struct PopstationBlobs {
    let basicTOC, psTitleData, startDatHeader, startDatFooter, logoBuffer, dataPSPBody: Data
    var bootBytes: Int { startDatHeader.count + logoBuffer.count + startDatFooter.count }

    struct InvalidResource: LocalizedError {
        let name: String
        var errorDescription: String? {
            "The conversion file \(name).bin is missing or incomplete. Reinstall EBOOT Studio and try again."
        }
    }

    // The converter patches fixed offsets in these files. Validate the whole
    // set before writing, even when the app was only partially extracted.
    init(locate: (String, String) -> URL? = EngineResources.url) throws {
        func load(_ name: String, size: Int) throws -> Data {
            guard let url = locate(name, "bin"), let data = try? Data(contentsOf: url),
                  data.count == size else { throw InvalidResource(name: name) }
            return data
        }
        basicTOC = try load("_basic_toc", size: 40)
        psTitleData = try load("_pstitledata", size: 1024)
        startDatHeader = try load("_startdatheader", size: 80)
        startDatFooter = try load("_startdatfooter", size: 4976)
        logoBuffer = try load("_logo_buffer", size: 10344)
        dataPSPBody = try load("_datapspbody", size: 19008)
    }
}

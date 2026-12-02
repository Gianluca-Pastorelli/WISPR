// WISPR - Workflow for Image Stitching, Processing and Registration
// A toolbox for batch image manipulation.
// Requires Fiji with Grid/Collection stitching and Landmark Correspondences.
// Native dialog cancellation or plugin errors may abort the macro.
macro "WISPR" {
    while (true) {
        Dialog.create("WISPR");
        Dialog.addMessage("Workflow for Image Stitching, Processing and Registration");
        Dialog.addMessage("A toolbox for batch image manipulation.");
        Dialog.addRadioButtonGroup("Select a tool:", newArray(
            "1. Batch Grid Stitching", "2. Batch Image Processing",
            "3. Batch Image Registration", "Exit WISPR"), 4, 1, "1. Batch Grid Stitching");
        Dialog.show();
        choice = Dialog.getRadioButton();
        if (choice == "Exit WISPR") break;
        // WISPR integration: snapshot existing images before each operation.
        existing = wisprImageIDs();
        if (choice == "1. Batch Grid Stitching") {
            batchGridStitching();
            setBatchMode(false);
        } else if (choice == "2. Batch Image Processing") {
            batchImageProcessing();
        } else {
            batchImageRegistration();
        }
        wisprCloseNewImages(existing); 
        // WISPR integration: allow inspection of the Log
        // before reopening the launcher.
waitForUser("WISPR - Review results",
    "Review the Log window and processing results.\n" +
    "Click OK when ready to return to the WISPR launcher.");
    }
}

function batchGridStitching() {
    // ================================================================
    // Batch elemental map stitching with optional GLOBAL correction
    //
    // Folder structure:
    //   Dataset/Area_01/Fe.tif, Ca.tif, CoK.tif, ...
    //   Dataset/Area_02/Fe.tif, Ca.tif, CoK.tif, ...
    //
    // Registered configuration names (e.g. Area_01.tif) identify folders.
    // Element TIFF filenames must be identical across tile folders.
    // The registered 2D positions are reused as 2D X/Y.
    // Output: Dataset/Stitched_Results/<element>.tiff
    // NOTE: corrected images are intended for visualization, not quantitation.
    // ================================================================

    Dialog.create("Batch Grid Stitching");
    Dialog.addDirectory("Parent dataset folder:", "");
    Dialog.addFile("Registered tile configuration:", "");
    Dialog.addCheckbox("Enable global intensity correction", false);
    Dialog.show();

    root = Dialog.getString();
    configPath = Dialog.getString();
    adjustIntensity = Dialog.getCheckbox();

    // Fixed overlap-sampling parameters (edit here if necessary).
    minSignal = 5;
    maxSignal = 65534;
    sampleStep = 4;
    minSamples = 100;
    weightCap = 10000;
    maxIterations = 20000;
    tolerance = 0.0000001;

    if (root == "" || !File.isDirectory(root) || !File.exists(configPath)) {
        showMessage("WISPR", "Select a valid dataset and configuration.");
        return;
    }
    if (!endsWith(root, "/") && !endsWith(root, "\\")) root += File.separator;
    output = root + "Stitched_Results" + File.separator;
    work = output + "_grid_work_" + getTime() + File.separator;
    File.makeDirectory(output);
    logStart = lengthOf(getInfo("log"));
    getDateAndTime(year, month, dayOfWeek, day, hour, minute, second, msec);  runStamp = d2s(year, 0) + "-" +     IJ.pad(month + 1, 2) + "-" +     IJ.pad(day, 2) + "_" +     IJ.pad(hour, 2) + "-" +     IJ.pad(minute, 2) + "-" +     IJ.pad(second, 2);
    print("WISPR - Batch Grid Stitching: " + runStamp);
    print("Dataset: " + root + "\nConfiguration: " + configPath);
    print("Global correction: " + adjustIntensity);
    print("Signal limits: " + minSignal + ", " + maxSignal + "; sampling: " + sampleStep);
    print("Minimum samples: " + minSamples + "; weight cap: " + weightCap);
    print("Iterations: " + maxIterations + "; tolerance: " + tolerance);
    print("Output: " + output);

    // --- Read registered tile configuration. ---
    configText = replace(File.openAsString(configPath), "\r", "");
    lines = split(configText, "\n");
    tileNames = newArray(0);
    xPos = newArray(0);
    yPos = newArray(0);
    zPos = newArray(0);
    dim = 0;

    for (i = 0; i < lines.length; i++) {
        line = trim(lines[i]);
        if (line == "" || startsWith(line, "#")) continue;
        if (startsWith(line, "dim")) {
            d = split(line, "=");
            dim = parseInt(trim(d[1]));
            continue;
        }
        fields = split(line, ";");
        if (fields.length < 3) continue;
        filename = trim(fields[0]);
        filename = replace(filename, "\\", "/");
        parts = split(filename, "/");
        filename = parts[parts.length - 1];
        dot = lastIndexOf(filename, ".");
        if (dot >= 0) folderName = substring(filename, 0, dot);
        else folderName = filename;
        coord = replace(trim(fields[2]), "(", "");
        coord = replace(coord, ")", "");
        xyz = split(coord, ",");
        if (xyz.length < 2) { // WISPR integration: return to menu
            showMessage("WISPR", "Invalid coordinates: " + line);
            return;
        }
        x = parseFloat(trim(xyz[0]));
        y = parseFloat(trim(xyz[1]));
        z = 0;
        if (xyz.length > 2) z = parseFloat(trim(xyz[2]));
        tileNames = Array.concat(tileNames, folderName);
        xPos = Array.concat(xPos, x);
        yPos = Array.concat(yPos, y);
        zPos = Array.concat(zPos, z);
    }

    nTiles = tileNames.length;
    if (nTiles < 2) { // WISPR integration: return to menu
            showMessage("WISPR", "At least two registered tiles are required.");
            return;
        }
    if (dim != 2 && dim != 3) { // WISPR integration: return to menu
            showMessage("WISPR", "Configuration must have dim = 2 or dim = 3.");
            return;
        }
    for (t = 1; t < nTiles; t++) {
        if (abs(zPos[t] - zPos[0]) > 0.000001)
            { // WISPR integration: return to menu
            showMessage("WISPR", "Non-planar Z positions are not supported.");
            return;
        }
    }
    for (t = 0; t < nTiles; t++) {
        folder = root + tileNames[t] + File.separator;
        if (!File.isDirectory(folder)) { // WISPR integration: return to menu
            showMessage("WISPR", "Missing tile folder: " + folder);
            return;
        }
        print("Matched tile: " + tileNames[t]);
    }

    elements = getFileList(root + tileNames[0] + File.separator);
    Array.sort(elements);
    missing = 0;
    bandCount = 0;
    for (e = 0; e < elements.length; e++) {
        if (!wisprSupported(elements[e], 1)) continue;
        bandCount++;
        for (t = 0; t < nTiles; t++) {
            source = root + tileNames[t] + File.separator + elements[e];
            if (!File.exists(source)) { print("MISSING: " + source); missing++; }
        }
    }
    if (missing > 0 || bandCount == 0) {
        print("Validation failed: missing maps=" + missing + "; expected bands=" + bandCount);
        wisprSaveReport(output, runStamp, logStart);
        showMessage("WISPR", "Dataset validation failed. Inspect the Log.");
        return;
    }
    print("Expected band validation passed: " + bandCount);
    File.makeDirectory(work);
    if (adjustIntensity) {
        csvPath = output + "Intensity_Correction_" + runStamp + ".csv";
        File.saveString("Slice,Tile,Correction_Factor,Connected\n", csvPath);
    }
    processed = 0;
    setBatchMode(true);

    for (e = 0; e < elements.length; e++) {
        element = elements[e];
        lower = toLowerCase(element);
        if (!endsWith(lower, ".tif") && !endsWith(lower, ".tiff")) continue;
        print("\n=== Processing " + element + " ===");

        for (t = 0; t < nTiles; t++) {
            source = root + tileNames[t] + File.separator + element;
            if (!File.exists(source)) { // WISPR integration: return to menu
            showMessage("WISPR", "Missing elemental map: " + source);
            return;
        }
        }

        factors = newArray(nTiles);
        logFactor = newArray(nTiles);
        connected = newArray(nTiles);
        edgeRatio = newArray(nTiles*nTiles);
        edgeWeight = newArray(nTiles*nTiles);
        for (t = 0; t < nTiles; t++) {
            factors[t] = 1.0;
            logFactor[t] = 0;
            connected[t] = 0;
        }
        connected[0] = 1;

        if (adjustIntensity) {
            // Measure every spatially overlapping pair.
            for (a = 0; a < nTiles; a++) {
                for (b = a+1; b < nTiles; b++) {
                    pathA = root + tileNames[a] + File.separator + element;
                    pathB = root + tileNames[b] + File.separator + element;
                    open(pathA);
                    idA = getImageID();
                    wA = getWidth();
                    hA = getHeight();
                    open(pathB);
                    idB = getImageID();
                    wB = getWidth();
                    hB = getHeight();

                    x0 = Math.ceil(Math.max(xPos[a], xPos[b]));
                    y0 = Math.ceil(Math.max(yPos[a], yPos[b]));
                    x1 = Math.floor(Math.min(xPos[a]+wA, xPos[b]+wB));
                    y1 = Math.floor(Math.min(yPos[a]+hA, yPos[b]+hB));

                    if (x1 > x0 && y1 > y0) {
                        capacity = (Math.floor((x1-x0-1)/sampleStep)+1) *
                                   (Math.floor((y1-y0-1)/sampleStep)+1);
                        samples = newArray(capacity);
                        nValid = 0;
                        for (yy = y0; yy < y1; yy += sampleStep) {
                            for (xx = x0; xx < x1; xx += sampleStep) {
                                ax = round(xx-xPos[a]);
                                ay = round(yy-yPos[a]);
                                bx = round(xx-xPos[b]);
                                by = round(yy-yPos[b]);
                                if (ax < 0 || ay < 0 || bx < 0 || by < 0 ||
                                    ax >= wA || ay >= hA || bx >= wB || by >= hB)
                                    continue;
                                selectImage(idA);
                                va = getPixel(ax, ay);
                                selectImage(idB);
                                vb = getPixel(bx, by);
                                if (va > minSignal && vb > minSignal &&
                                    va < maxSignal && vb < maxSignal) {
                                    samples[nValid] = va/vb;
                                    nValid++;
                                }
                            }
                        }
                        if (nValid >= minSamples) {
                            samples = Array.trim(samples, nValid);
                            Array.sort(samples);
                            mid = Math.floor(nValid/2);
                            if (nValid % 2 == 1) ratio = samples[mid];
                            else ratio = (samples[mid-1] + samples[mid])/2;
                            if (ratio > 0) {
                                idx = a*nTiles+b;
                                edgeRatio[idx] = log(ratio);
                                edgeWeight[idx] = Math.min(nValid, weightCap);
                                print(tileNames[a] + " / " + tileNames[b] +
                                      ": median ratio=" + ratio +
                                      ", samples=" + nValid);
                            }
                        }
                    }
                    selectImage(idB); close();
                    selectImage(idA); close();
                }
            }

            // Determine which tiles have a valid path to reference tile 0.
            for (pass = 0; pass < nTiles; pass++) {
                for (a = 0; a < nTiles; a++) {
                    for (b = a+1; b < nTiles; b++) {
                        idx = a*nTiles+b;
                        if (edgeWeight[idx] > 0) {
                            if (connected[a] == 1) connected[b] = 1;
                            if (connected[b] == 1) connected[a] = 1;
                        }
                    }
                }
            }
            for (t = 0; t < nTiles; t++) {
                if (connected[t] != 1)
                    print("WARNING: No valid overlap path to " + tileNames[t] +
                          " for " + element + "; leaving factor at 1.0.");
            }

            // Weighted global least squares in log-space.
            // Edge (a,b) means logFactor[b]-logFactor[a]=edgeRatio[a,b].
            // Reference tile 0 stays fixed at logFactor[0]=0.
            converged = false;
            for (iter = 0; iter < maxIterations; iter++) {
                maxChange = 0;
                for (t = 1; t < nTiles; t++) {
                    if (connected[t] != 1) continue;
                    numerator = 0;
                    denominator = 0;
                    for (j = 0; j < nTiles; j++) {
                        if (j == t || connected[j] != 1) continue;
                        if (t < j) {
                            idx = t*nTiles+j;
                            target = logFactor[j]-edgeRatio[idx];
                        } else {
                            idx = j*nTiles+t;
                            target = logFactor[j]+edgeRatio[idx];
                        }
                        w = edgeWeight[idx];
                        if (w > 0) {
                            numerator += w*target;
                            denominator += w;
                        }
                    }
                    if (denominator > 0) {
                        newValue = numerator/denominator;
                        maxChange = Math.max(maxChange, abs(newValue-logFactor[t]));
                        logFactor[t] = newValue;
                    }
                }
                if (maxChange < tolerance) {
                    converged = true;
                    break;
                }
            }
            if (!converged)
                print("WARNING: Global correction did not fully converge for " +
                      element + "; using current estimated factors.");

            for (t = 0; t < nTiles; t++) {
                if (connected[t] != 1) factors[t] = 1.0;
                else factors[t] = exp(logFactor[t]);
                print(tileNames[t] + ": global correction factor=" + factors[t]);
                File.append(wisprCSV(element) + "," + wisprCSV(tileNames[t]) + "," + factors[t] + "," + connected[t] + "\n", csvPath);
                if (factors[t] > 3 || factors[t] < 1/3)
                    print("WARNING: Large correction factor for " + tileNames[t]);
            }
        }

        // Prepare a planar 2D layout for 2D elemental TIFFs.
        config = "dim = 2\n";
        for (t = 0; t < nTiles; t++) {
            source = root + tileNames[t] + File.separator + element;
            tileFile = "tile_" + IJ.pad(t+1, 3) + ".tif";
            target = work + tileFile;
            if (File.exists(target)) File.delete(target);
            if (adjustIntensity && factors[t] != 1.0) {
                open(source);
                run("32-bit");
                run("Multiply...", "value=" + factors[t]);
                saveAs("Tiff", target);
                close();
            } else {
                File.copy(source, target);
            }
            config += tileFile + "; ; (" + xPos[t] + ", " + yPos[t] + ")\n";
        }
        File.saveString(config, work + "TileConfiguration.txt");

        before = nImages;
        run("Grid/Collection stitching",
            "type=[Positions from file] " +
            "order=[Defined by TileConfiguration] " +
            "directory=[" + work + "] " +
            "layout_file=TileConfiguration.txt " +
            "fusion_method=[Linear Blending] " +
            "regression_threshold=0.30 " +
            "max/avg_displacement_threshold=2.50 " +
            "absolute_displacement_threshold=3.50 " +
            "compute_overlap=false " +
            "subpixel_accuracy=false " +
            "computation_parameters=[Save memory (but be slower)] " +
            "image_output=[Fuse and display]");
        if (nImages <= before)
            { // WISPR integration: return to menu
            showMessage("WISPR", "No fused image produced for " + element +
                 ". Temporary files were retained in " + work);
            return;
        }

        dot = lastIndexOf(element, ".");
        if (dot >= 0) name = substring(element, 0, dot);
        else name = element;
        saveAs("Tiff", output + name + ".tiff");
        // WISPR integration: close only the fused output.
        close();
        for (t = 0; t < nTiles; t++) {
            tileFile = "tile_" + IJ.pad(t+1, 3) + ".tif";
            File.delete(work + tileFile);
        }
        processed++;
        print("Saved " + name + ".tiff");
    }

    File.delete(work + "TileConfiguration.txt");
    File.delete(work);
    setBatchMode(false);
    print("Stitched maps: " + processed);
    print("Finished,", processed + " elemental maps stitched.\nOutput: " + output);
    wisprSaveReport(output, runStamp, logStart);
}

function batchImageProcessing() {
    // ===========================
    // Batch Image Processing Tool
    // ===========================

    // --- User Input Window ---
    Dialog.create("Batch Image Processing");

    Dialog.addMessage("Select folders");
    Dialog.addDirectory("Input folder:", "");
    Dialog.addDirectory("Output folder:", "");
    Dialog.addMessage("WARNING:\nOriginal files will be overwritten if input and output folders are the same,\nunless the output format is changed.");

    Dialog.addCheckbox("Enable resizing (specify one dimension to preserve aspect ratio, or both to resize freely)", false);
    Dialog.addNumber("Target width (px):", 1000);
    Dialog.addNumber("Target height (px):", 1000);
    Dialog.addChoice("Interpolation:",
        newArray("None (nearest neighbor)", "Bilinear", "Bicubic"),
        "None (nearest neighbor)");

    Dialog.addCheckbox("Enable cropping", false);
    Dialog.addNumber("Crop width (px):", 1000);
    Dialog.addNumber("Crop height (px):", 1000);
    Dialog.addChoice("Crop position:",
        newArray("Center", "Top left", "Top right",
                 "Bottom left", "Bottom right"),
        "Center");

    Dialog.addMessage("Rotation and flipping");
    Dialog.addChoice("Rotate",
        newArray("No", "90 deg clockwise", "90 deg counterclockwise", "180 deg"),
        "No");
    Dialog.addCheckbox("Flip horizontal (left becomes right)", false);
    Dialog.addCheckbox("Flip vertical (up becomes down)", false);

    Dialog.addMessage("Conversions and enhancements");
    Dialog.addCheckbox("Convert indexed to gray LUT", false);
    Dialog.addCheckbox("Normalize contrast", false);
    Dialog.addCheckbox("Convert to 8-bit", false);

    Dialog.addMessage("Output format");
    Dialog.addChoice("Save images as:",
        newArray("Same as original", "TIFF", "JPEG", "PNG"),
        "Same as original");
    Dialog.addChoice("Output arrangement:",
        newArray("Separate images", "Image sequence (TIFF stack)"),
        "Separate images");
    Dialog.addCheckbox("Sort images by brightness (brightest first)", false);

    Dialog.show();

    // --- Read user choices ---
    inputDir      = Dialog.getString();
    outputDir     = Dialog.getString();

    doResize      = Dialog.getCheckbox();
    tWidth        = Dialog.getNumber();
    tHeight       = Dialog.getNumber();
    interp        = Dialog.getChoice();

    doCrop        = Dialog.getCheckbox();
    cropWidth     = Dialog.getNumber();
    cropHeight    = Dialog.getNumber();
    cropPosition  = Dialog.getChoice();

    rotation      = Dialog.getChoice();
    flipH         = Dialog.getCheckbox();
    flipV         = Dialog.getCheckbox();

    toGrayLUT     = Dialog.getCheckbox();
    normalize     = Dialog.getCheckbox();
    to8bit        = Dialog.getCheckbox();

    saveFormat        = Dialog.getChoice();
    outputArrangement = Dialog.getChoice();
    addRank           = Dialog.getCheckbox();

    // --- Validate output settings ---

    if (outputArrangement == "Image sequence (TIFF stack)" &&
        (saveFormat == "JPEG" || saveFormat == "PNG")) {

        { // WISPR integration: return to menu
            showMessage("WISPR", "Output warning:\n\n" +
             "JPEG and PNG do not support multipage image stacks.\n\n" +
             "Please select TIFF or Same as original.");
            return;
        }
    }

    if (outputArrangement == "Image sequence (TIFF stack)" && addRank) {

        { // WISPR integration: return to menu
            showMessage("WISPR", "Output warning:\n\n" +
             "Brightness ranking is currently only available\n" +
             "when saving separate images.\n\n" +
             "Please disable brightness ranking or select\n" +
             "Separate images.");
            return;
        }
    }

    // WISPR integration: validate input before opening images.
    if (inputDir == "" || outputDir == "" || !File.isDirectory(inputDir)) {
        showMessage("WISPR", "Select valid input and output folders.");
        return;
    }
    if (doResize && (isNaN(tWidth) || tWidth <= 0) && (isNaN(tHeight) || tHeight <= 0)) {
        showMessage("WISPR", "Specify at least one positive resize dimension.");
        return;
    }
    // Ensure directory format ends with /
    if (!endsWith(inputDir, File.separator)) {
        inputDir += File.separator;
    }

    if (!endsWith(outputDir, File.separator)) {
        outputDir += File.separator;
    }

    // Create output folder if it does not exist
    if (!File.exists(outputDir)) {
        File.makeDirectory(outputDir);
    }

    // Get list of images
    list = getFileList(inputDir);
    Array.sort(list);

    logStart = lengthOf(getInfo("log"));
    getDateAndTime(year, month, dayOfWeek, day, hour, minute, second, msec);  runStamp = d2s(year, 0) + "-" +     IJ.pad(month + 1, 2) + "-" +     IJ.pad(day, 2) + "_" +     IJ.pad(hour, 2) + "-" +     IJ.pad(minute, 2) + "-" +     IJ.pad(second, 2);
    print("WISPR - Batch Image Processing: " + runStamp);
    print("Input: " + inputDir + "\nOutput: " + outputDir);
    print("Resize: " + doResize + "; width: " + tWidth + "; height: " + tHeight + "; interpolation: " + interp + "; average when downsizing: enabled");
    print("Crop: " + doCrop + "; width: " + cropWidth + "; height: " + cropHeight + "; position: " + cropPosition);
    print("Rotation: " + rotation + "; horizontal flip: " + flipH + "; vertical flip: " + flipV);
    print("Gray LUT: " + toGrayLUT + "; normalize: " + normalize + "; 8-bit: " + to8bit);
    print("Format: " + saveFormat + "; arrangement: " + outputArrangement + "; brightness rank: " + addRank);
    candidates = newArray(0);
    conflicts = 0;
    count = 0;
    for (i = 0; i < list.length; i++) {
        file = list[i];
        if (!wisprSupported(file, 0) || File.isDirectory(inputDir + file)) continue;
        count++;
        if (outputArrangement == "Image sequence (TIFF stack)") continue;
        dest = file;
        base = substring(file, 0, lastIndexOf(file, "."));
        if (saveFormat == "TIFF") dest = base + ".tif";
        if (saveFormat == "JPEG") dest = base + ".jpg";
        if (saveFormat == "PNG") dest = base + ".png";
        if (wisprNameExists(candidates, toLowerCase(dest))) {
            print("Duplicate output name: " + dest); conflicts++;
        }
        candidates = Array.concat(candidates, toLowerCase(dest));
        if (File.exists(outputDir + dest)) print("WARNING: Existing output: " + dest);
    }
    if (outputArrangement == "Image sequence (TIFF stack)" && File.exists(outputDir + "Processed_Sequence.tif"))
        print("WARNING: Existing output: Processed_Sequence.tif");
    if (count == 0 || conflicts > 0 || (doCrop && (isNaN(cropWidth) || isNaN(cropHeight) || cropWidth <= 0 || cropHeight <= 0))) {
        print("Validation failed: check images, duplicate names and crop dimensions.");
        wisprSaveReport(outputDir, runStamp, logStart);
        showMessage("WISPR", "Dataset validation failed. Inspect the Log.");
        return;
    }
    print("Supported input images: " + count);

    // Remember exactly which output files were created
    outputFiles = newArray(list.length);
    outputCount = 0;

    // --- Prepare image sequence ---
    stackCount = 0;

    if (outputArrangement == "Image sequence (TIFF stack)") {

        tempDir = outputDir + "__sequence_temp_" + getTime() + File.separator;

        File.makeDirectory(tempDir);

        stackWidth = -1;
        stackHeight = -1;
        stackBitDepth = -1;
    }

    // ---------------------------
    // Processing Loop
    // ---------------------------

    for (i = 0; i < list.length; i++) {

        file = list[i];
        lower = toLowerCase(file);

        // Process only common image formats
        if (endsWith(lower, ".tif") || endsWith(lower, ".tiff") ||
            endsWith(lower, ".jpg") || endsWith(lower, ".jpeg") ||
            endsWith(lower, ".png")) {

            fullPath = inputDir + file;

            print("Processing: " + fullPath);

            open(fullPath);

            // --- Resize ---
    if (doResize) {

        // WISPR integration: preserve requested dimensions for each image.
        resizeWidth = tWidth;
        resizeHeight = tHeight;
        imageWidth = getWidth();
        imageHeight = getHeight();

        if (isNaN(resizeWidth) || resizeWidth <= 0) {
            resizeWidth = round(imageWidth * resizeHeight / imageHeight);

        } else if (isNaN(resizeHeight) || resizeHeight <= 0) {
            resizeHeight = round(imageHeight * resizeWidth / imageWidth);
        }

        interpParam = " interpolation=" + interp;

        run("Size...",
            "width=" + resizeWidth +
            " height=" + resizeHeight +
            " average" +
            interpParam);
    }

            // --- Crop ---
            if (doCrop) {

                imageWidth = getWidth();
                imageHeight = getHeight();

                // Check that crop dimensions are valid
                if (cropWidth <= 0 || cropHeight <= 0) {

                    { // WISPR integration: return to menu
            showMessage("WISPR", "Cropping error:\nCrop dimensions must be greater than zero.");
            return;
        }

                }

                if (cropWidth > imageWidth || cropHeight > imageHeight) {

                    { // WISPR integration: return to menu
            showMessage("WISPR", "Cropping error:\n\n" +
                         "Requested crop: " + cropWidth + " x " + cropHeight + " px\n" +
                         "Image dimensions: " + imageWidth + " x " + imageHeight + " px\n\n" +
                         "The crop is larger than the available image area.\n" +
                         "Processing stopped.");
            return;
        }

                }

                // Calculate crop origin
                if (cropPosition == "Center") {

                    x = (imageWidth - cropWidth) / 2;
                    y = (imageHeight - cropHeight) / 2;

                } else if (cropPosition == "Top left") {

                    x = 0;
                    y = 0;

                } else if (cropPosition == "Top right") {

                    x = imageWidth - cropWidth;
                    y = 0;

                } else if (cropPosition == "Bottom left") {

                    x = 0;
                    y = imageHeight - cropHeight;

                } else if (cropPosition == "Bottom right") {

                    x = imageWidth - cropWidth;
                    y = imageHeight - cropHeight;

                }

                // Apply crop
                makeRectangle(x, y, cropWidth, cropHeight);
                run("Crop");
            }

            // --- Rotation and flipping ---
            if (rotation == "90 deg clockwise") {

                run("Rotate 90 Degrees Right");

            } else if (rotation == "90 deg counterclockwise") {

                run("Rotate 90 Degrees Left");

            } else if (rotation == "180 deg") {

                run("Rotate 90 Degrees Right");
                run("Rotate 90 Degrees Right");
            }

            if (flipH) {
                run("Flip Horizontally");
            }

            if (flipV) {
                run("Flip Vertically");
            }

            // --- Convert LUT indexed → gray ---
            if (toGrayLUT) {
                run("Grays");
            }

            // --- Normalize contrast ---
            if (normalize) {
                run("Enhance Contrast...", "saturated=0.35 normalize");
            }

            // --- Convert to 8 bit ---
            if (to8bit) {
                run("8-bit");
            }

            // -------------------------------------------------
            // Determine output filename
            // -------------------------------------------------

            dotIndex = lastIndexOf(file, ".");

            if (dotIndex == -1) {
                nameWithoutExt = file;
            } else {
                nameWithoutExt = substring(file, 0, dotIndex);
            }

            // -------------------------------------------------
            // Save processed image
            // -------------------------------------------------

            if (outputArrangement == "Image sequence (TIFF stack)") {

                // Check that all images have compatible dimensions
                // and bit depth for stacking

                imageWidth = getWidth();
                imageHeight = getHeight();
                imageBitDepth = bitDepth();

                if (stackCount == 0) {

                    stackWidth = imageWidth;
                    stackHeight = imageHeight;
                    stackBitDepth = imageBitDepth;

                } else {

                    if (imageWidth != stackWidth ||
                        imageHeight != stackHeight ||
                        imageBitDepth != stackBitDepth) {

                        { // WISPR integration: return to menu
            showMessage("WISPR", "Stack error:\n\n" +
                             "All images must have identical dimensions\n" +
                             "and bit depth to create a stack.\n\n" +
                             "Problem image: " + file);
            return;
        }

                    }
                }

                // Save temporary TIFF with sequential filename

                tempFile = "slice_" + IJ.pad(stackCount + 1, 6) + ".tif";

                saveAs("Tiff", tempDir + tempFile);

                stackCount++;

            } else {

                // Original individual image saving logic

                if (saveFormat != "Same as original") {

                    if (saveFormat == "TIFF") {

                        outputFile = nameWithoutExt + ".tif";
                        saveAs("Tiff", outputDir + outputFile);

                    } else if (saveFormat == "JPEG") {

                        outputFile = nameWithoutExt + ".jpg";
                        saveAs("Jpeg", outputDir + outputFile);

                    } else if (saveFormat == "PNG") {

                        outputFile = nameWithoutExt + ".png";
                        saveAs("PNG", outputDir + outputFile);
                    }

                } else {

                    // Preserve original format
                    if (endsWith(lower, ".tif") ||
                        endsWith(lower, ".tiff")) {

                        outputFile = file;
                        saveAs("Tiff", outputDir + outputFile);

                    } else if (endsWith(lower, ".jpg") ||
                               endsWith(lower, ".jpeg")) {

                        outputFile = file;
                        saveAs("Jpeg", outputDir + outputFile);

                    } else if (endsWith(lower, ".png")) {

                        outputFile = file;
                        saveAs("PNG", outputDir + outputFile);
                    }
                }

                outputFiles[outputCount] = outputFile;
                outputCount++;
            }

            // Close processed image
            close();
        }
    }

    // ---------------------------
    // Create Image Sequence
    // ---------------------------

    if (outputArrangement == "Image sequence (TIFF stack)" &&
        stackCount > 0) {

        print("Creating image sequence...");

        // Open temporary images as a stack
        File.openSequence(tempDir);

        // Verify number of slices
        getDimensions(width, height, channels, slices, frames);

        if (channels * slices * frames != stackCount) {

            { // WISPR integration: return to menu
            showMessage("WISPR", "Stack error:\n\n" +
                 "Expected image planes: " + stackCount + "\n" +
                 "Actual image planes: " +
    				(channels * slices * frames) + "\n\n" +
                 "Sequence creation failed.");
            return;
        }
        }

        // Save final stack as TIFF
        saveAs("Tiff", outputDir + "Processed_Sequence.tif");

        close();

        // Delete temporary images
        tempFiles = getFileList(tempDir);

        for (i = 0; i < tempFiles.length; i++) {
            File.delete(tempDir + tempFiles[i]);
        }

        // Remove temporary folder
        File.delete(tempDir);

        print("Image sequence completed.");
    }

    // ---------------------------
    // Brightness Ranking
    // ---------------------------

    if (addRank && outputCount > 0) {

        print("Calculating brightness ranking...");

        // Arrays for brightness and filenames
        brightness = newArray(outputCount);
        rankFiles = newArray(outputCount);

        // -----------------------------------------
        // Measure brightness of FINAL output images
        // -----------------------------------------

        for (i = 0; i < outputCount; i++) {

            file = outputFiles[i];

            print("Measuring: " + file);

            open(outputDir + file);

            getRawStatistics(nPixels, mean);

            // Sum brightness
            brightness[i] = mean * nPixels;

            rankFiles[i] = file;

            close();
        }

        // -----------------------------------------
        // Sort brightest → darkest
        // -----------------------------------------

        Array.sort(brightness, rankFiles);

        Array.reverse(brightness);
        Array.reverse(rankFiles);

        // -----------------------------------------
        // Rename files according to brightness rank
        // -----------------------------------------

        // First rename to temporary unique names.
        // This prevents filename collisions while
        // swapping files around.
        tempNames = newArray(outputCount);

        for (i = 0; i < outputCount; i++) {

            oldName = rankFiles[i];

            tempName = "__rank_tmp_" + i + "_" + oldName;

            File.rename(
                outputDir + oldName,
                outputDir + tempName
            );

            tempNames[i] = tempName;
        }

        // -----------------------------------------
        // Rename temporary files to final names
        // -----------------------------------------

        for (i = 0; i < outputCount; i++) {

            oldName = rankFiles[i];

            // Split extension
            dotIndex = lastIndexOf(oldName, ".");

            if (dotIndex == -1) {

                base = oldName;
                ext = "";

            } else {

                base = substring(oldName, 0, dotIndex);
                ext = substring(oldName, dotIndex);
            }

            // Four-digit brightness rank
            rank = IJ.pad(i + 1, 4);

            newName = rank + "_" + base + ext;

            print("Rank " + rank + ": " + oldName);

            File.rename(
                outputDir + tempNames[i],
                outputDir + newName
            );
        }

        print("Brightness ranking completed.");
    }

    print("Processing completed.");
    print("Separate outputs: " + outputCount + "; stack planes: " + stackCount);
    wisprSaveReport(outputDir, runStamp, logStart);
}

function batchImageRegistration() {
// =============================
// Batch Image Registration Tool
// =============================

// WISPR integration: explicit image IDs and no destructive ROI Manager reset.

    Reference_Path = File.openDialog("Choose the reference image.");
    if (Reference_Path == "") return;
    open(Reference_Path);
    referenceID = getImageID();
    // Unique titles are required by the registration plugin.
    rename("WISPR_reference_" + getTime());
    Reference_Image = getTitle();
    dir = getDirectory("Choose the folder containing the target images.\nAll target images must already be registered to one another.");
    if (dir == "") return;
    allFiles = getFileList(dir);
    files = newArray(0);
    for (i = 0; i < allFiles.length; i++) {
        lower = toLowerCase(allFiles[i]);
        if (!File.isDirectory(dir + allFiles[i]) && (endsWith(lower, ".tif") || endsWith(lower, ".tiff") || endsWith(lower, ".png") || endsWith(lower, ".jpg") || endsWith(lower, ".jpeg")))
            files = Array.concat(files, allFiles[i]);
    }
    if (files.length == 0) {
        showMessage("WISPR", "No supported target images found.");
        return;
    }
    logStart = lengthOf(getInfo("log"));
    getDateAndTime(year, month, dayOfWeek, day, hour, minute, second, msec);  runStamp = d2s(year, 0) + "-" +     IJ.pad(month + 1, 2) + "-" +     IJ.pad(day, 2) + "_" +     IJ.pad(hour, 2) + "-" +     IJ.pad(minute, 2) + "-" +     IJ.pad(second, 2);
    // Keep original sequence loading; use the first target as a single-image fallback.
    if (files.length == 1) open(dir + files[0]);
    else File.openSequence(dir);
    stackID = getImageID();
    getDimensions(refWidth, refHeight, channels, slices, frames);
    selectImage(referenceID);
    waitForUser("Reference landmarks", "Select at least 10 well-distributed points on the reference image using the multi-point selection tool.");
    if (selectionType() != 10) {
        showMessage("WISPR", "A reference point selection is required.");
        return;
    }
    getSelectionCoordinates(rx, ry);
    selectImage(stackID);
    waitForUser("Target landmarks", "Select the corresponding points in the same order on the target image sequence (zoom in if needed).");
    if (selectionType() != 10) {
        showMessage("WISPR", "A target point selection is required.");
        return;
    }
    getSelectionCoordinates(tx, ty);
//    if (rx.length < 10 || rx.length != tx.length) {
//        showMessage("WISPR", "Select at least 10 matching landmarks on both images.");
//        return;
//    }
    Dialog.create("Registration settings");
    Dialog.addChoice("Interpolation:", newArray("None (nearest neighbor)", "Bilinear"), "None (nearest neighbor)");
    Dialog.show();
    registrationInterp = Dialog.getChoice();
    interpOption = "";
    if (registrationInterp == "Bilinear") interpOption = " interpolate";
    print("WISPR - Batch Image Registration: " + runStamp);
    print("Reference: " + Reference_Path + "\nTargets: " + dir);
    print("Interpolation: " + registrationInterp + "; Least Squares, Affine, alpha=1, mesh=32");
    // WISPR integration: reuse point coordinates directly, preserving all user ROIs.
    NewFolder = dir + "Registered" + File.separator;
    File.makeDirectory(NewFolder);
    // The original ten-point minimum remains disabled.
    if (rx.length != tx.length || rx.length < 3) {
        print("Registration validation failed: at least three matching points are required for affine fitting.");
        wisprSaveReport(NewFolder, runStamp, logStart);
        showMessage("WISPR", "Select at least three matching landmarks.");
        return;
    }
    conflicts = 0;
    candidates = newArray(0);
    for (i = 0; i < files.length; i++) {
        open(dir + files[i]);
        if (getWidth() != refWidth || getHeight() != refHeight) {
            print("Incompatible target dimensions: " + files[i]); conflicts++;
        }
        close();
        dest = files[i];
        if (!wisprSupported(dest, 1)) dest = substring(dest, 0, lastIndexOf(dest, ".")) + ".tif";
        if (wisprNameExists(candidates, toLowerCase(dest))) { print("Duplicate output name: " + dest); conflicts++; }
        candidates = Array.concat(candidates, toLowerCase(dest));
        if (File.exists(NewFolder + dest)) print("WARNING: Existing output: " + dest);
    }
    if (conflicts > 0) {
        print("Registration validation failed.");
        wisprSaveReport(NewFolder, runStamp, logStart);
        showMessage("WISPR", "Incompatible target images or duplicate output names. Inspect the Log.");
        return;
    }
    landmarkCSV = "Point,Reference_X,Reference_Y,Target_X,Target_Y\n";
for (p = 0; p < rx.length; p++) {
    landmarkCSV = landmarkCSV +
        d2s(p+1, 0) + "," +
        d2s(rx[p], 0) + "," +
        d2s(ry[p], 0) + "," +
        d2s(tx[p], 0) + "," +
        d2s(ty[p], 0) + "\n";
}
File.saveString(landmarkCSV, NewFolder + "Landmarks_" + runStamp + ".csv");
    print("Landmarks: " + rx.length + "; target dimensions: " + refWidth + " x " + refHeight);
    print("Output: " + NewFolder);
    for (i = 0; i < files.length; i++) {
        filename = files[i];
        before = wisprImageIDs();
        open(dir + filename);
        targetID = getImageID();
        rename("WISPR_target_" + getTime());
        Target_Image = getTitle();
        getDimensions(width, height, channels, slices, frames);
        if (width != refWidth || height != refHeight)
            print("WARNING: Different image dimensions: " + filename + " (" + width + " x " + height + ")");
        makeSelection("point", tx, ty);
        setOption("Changes", false);
        run("Landmark Correspondences",
            "source_image=[" + Target_Image + "] " +
            "template_image=[" + Reference_Image + "] " +
            "transformation_method=[Least Squares] " +
            "alpha=1 mesh_resolution=32 " +
            "transformation_class=Affine" + interpOption);
        // Require an identifiable new result rather than saving an unrelated image.
        after = wisprImageIDs();
        resultID = 0;
        resultCount = 0;
        for (j = 0; j < after.length; j++) {
            if (after[j] != targetID && !wisprContains(before, after[j])) {
                resultID = after[j];
                resultCount++;
            }
        }
        if (resultCount != 1) {
            showMessage("WISPR", "Could not identify a unique registration output for " + filename + ". No result saved for this image.");
            return;
        }
        selectImage(resultID);
        dot = lastIndexOf(filename, ".");
        lower = toLowerCase(filename);
        if (endsWith(lower, ".tif") || endsWith(lower, ".tiff"))
            saveAs("Tiff", NewFolder + filename);
        else
            saveAs("Tiff", NewFolder + substring(filename, 0, dot) + ".tif");
        wisprCloseNewImages(before);
    }
    print("Registration completed.");
    print("Registered images saved in: " + NewFolder);
    print("Registered images: " + files.length);
    wisprSaveReport(NewFolder, runStamp, logStart);
}

// WISPR integration: workspace helpers (image IDs are unique).
function wisprImageIDs() {
    ids = newArray(nImages);
    active = 0;
    if (nImages > 0) active = getImageID();
    for (k = 0; k < ids.length; k++) {
        selectImage(k + 1);
        ids[k] = getImageID();
    }
    if (active != 0 && isOpen(active)) selectImage(active);
    return ids;
}
function wisprContains(ids, id) {
    for (k = 0; k < ids.length; k++)
        if (ids[k] == id) return true;
    return false;
}
function wisprCloseNewImages(existing) {
    current = wisprImageIDs();
    for (q = 0; q < current.length; q++) {
        if (!wisprContains(existing, current[q]) && isOpen(current[q])) {
            selectImage(current[q]);
            setOption("Changes", false);
            close();
        }
    }
}

function wisprSaveReport(folder, stamp, start) {
    contents = getInfo("log");
    if (start > lengthOf(contents)) start = 0;
    File.saveString(substring(contents, start), folder + "WISPR_Log_" + stamp + ".txt");
}
function wisprCSV(value) {
    return "\"" + replace(value, "\"", "\"\"") + "\"";
}
function wisprSupported(name, tiffOnly) {
    lower = toLowerCase(name);
    if (endsWith(lower, ".tif") || endsWith(lower, ".tiff")) return true;
    if (tiffOnly) return false;
    return endsWith(lower, ".jpg") || endsWith(lower, ".jpeg") || endsWith(lower, ".png");
}

function wisprNameExists(names, name) {
    for (idxName = 0; idxName < names.length; idxName++)
        if (names[idxName] == name) return true;
    return false;
}
